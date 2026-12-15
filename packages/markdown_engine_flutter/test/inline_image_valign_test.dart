import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ParagraphNode, PictureInlineNode, TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        InlineMediaVAlign,
        RenderInlineMediaBaselineBox,
        debugLineBoxProbeLayoutCount,
        debugParagraphAlphabeticBaseline,
        debugResetLineBoxProbeLayoutCount,
        debugRtlPlaceholderProbeCount;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/image_sizing.dart'
    show MarkdownPercentSizedImage;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show inlineMediaVAlignOf;

const String _oneByOnePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const String _oneByOnePngDataUri = 'data:image/png;base64,$_oneByOnePngBase64';

final MarkdownThemeData _ahem20Theme = const MarkdownThemeData.light().copyWith(
  fontFamily: 'Ahem',
  fontSize: 20.0,
  lineHeight: 1.0,
);

void _clearImageCache() {
  imageCache
    ..clear()
    ..clearLiveImages();
}

Future<ui.Image> _decodeOneByOnePng(WidgetTester tester) async {
  final ui.Image? decoded = await tester.runAsync<ui.Image>(() async {
    final ui.Codec codec = await ui.instantiateImageCodec(
      base64Decode(_oneByOnePngBase64),
    );
    try {
      final ui.FrameInfo frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  });
  return decoded!;
}

Future<void> _decodeAllImages(WidgetTester tester) async {
  final List<(ImageProvider, BuildContext)> images =
      <(ImageProvider, BuildContext)>[
        for (final Element element in find.byType(Image).evaluate())
          ((element.widget as Image).image, element),
      ];
  await tester.runAsync(() async {
    for (final (ImageProvider provider, BuildContext context) in images) {
      await precacheImage(
        provider,
        context,
        onError: (Object _, StackTrace? _) {},
      );
    }
  });
  await tester.pump();
}

File _resolveChromeFixtureFile() {
  const String relativeFromPackage =
      'test/fixtures/chrome/inline_image_valign_chrome.json';
  final File fromPackage = File(relativeFromPackage);
  if (fromPackage.existsSync()) {
    return fromPackage;
  }
  const String relativeFromRoot =
      'packages/markdown_engine_flutter/$relativeFromPackage';
  final File fromRoot = File(relativeFromRoot);
  if (fromRoot.existsSync()) {
    return fromRoot;
  }
  throw StateError(
    'Unable to locate $relativeFromPackage from ${Directory.current.path}.',
  );
}

Future<void> _pumpMarkdown(
  WidgetTester tester, {
  required String markdown,
  required Key viewKey,
  MarkdownOptions options = const MarkdownOptions(resolveHtml: true),
  MarkdownThemeData? theme,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  double width = 800.0,
  double height = 400.0,
  TextScaler textScaler = TextScaler.noScaling,
  TextDirection? textDirection,
}) async {
  Widget content = Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: width,
      height: height,
      child: MarkdownView(
        markdown,
        key: viewKey,
        options: options,
        theme: theme ?? _ahem20Theme,
        delegates: delegates,
        selectable: false,
        padding: EdgeInsets.zero,
      ),
    ),
  );
  if (textDirection != null) {
    content = Directionality(textDirection: textDirection, child: content);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: textScaler),
            child: content,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
}

Future<void> _pumpDocument(
  WidgetTester tester, {
  required MarkdownDocument document,
  required Key viewKey,
  MarkdownThemeData? theme,
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  double width = 800.0,
  double height = 400.0,
  TextScaler textScaler = TextScaler.noScaling,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: textScaler),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                height: height,
                child: MarkdownView.document(
                  document: document,
                  key: viewKey,
                  theme: theme ?? _ahem20Theme,
                  delegates: delegates,
                  selectable: false,
                  padding: EdgeInsets.zero,
                ),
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

RenderInlineMediaBaselineBox _findMediaBaselineBox(
  WidgetTester tester,
  Key imageKey,
) {
  RenderObject? cursor = tester.renderObject<RenderBox>(find.byKey(imageKey));
  while (cursor != null) {
    if (cursor is RenderInlineMediaBaselineBox) {
      return cursor;
    }
    cursor = cursor.parent;
  }
  throw StateError('No RenderInlineMediaBaselineBox ancestor for $imageKey.');
}

double? _mediaActualBaseline(RenderInlineMediaBaselineBox box) {
  // ignore: invalid_use_of_protected_member
  return box.computeDistanceToActualBaseline(TextBaseline.alphabetic);
}

RenderParagraph _findOuterParagraph(WidgetTester tester, String substring) {
  final Finder finder = find.byWidgetPredicate(
    (Widget widget) =>
        widget is RichText &&
        widget.text
            .toPlainText(includeSemanticsLabels: false)
            .contains(substring),
  );
  expect(finder, findsOneWidget);
  return tester.renderObject<RenderParagraph>(finder);
}

Rect _rectInParagraph(RenderParagraph paragraph, RenderBox box) {
  final Offset topLeft = paragraph.globalToLocal(
    box.localToGlobal(Offset.zero),
  );
  final Offset bottomRight = paragraph.globalToLocal(
    box.localToGlobal(box.size.bottomRight(Offset.zero)),
  );
  return Rect.fromPoints(topLeft, bottomRight);
}

String _escapeHtmlAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _buildImgHtml({
  required String src,
  required String alt,
  required int width,
  required int height,
  String? align,
}) {
  final String alignAttr = align == null
      ? ''
      : ' align="${_escapeHtmlAttr(align)}"';
  return '<img src="$src" width="$width" height="$height"$alignAttr alt="$alt">';
}

void main() {
  group('inline image vertical alignment', () {
    // Mutation: leaving PlaceholderAlignment.middle at either the ImageNode or
    // PictureInlineNode WidgetSpan site centres the image vertically instead of
    // placing its bottom edge on the alphabetic baseline.
    testWidgets(
      'default baseline placement for raster images, picture, pixel width, '
      'and percent width',
      (WidgetTester tester) async {
        _clearImageCache();
        addTearDown(_clearImageCache);
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates rawImageDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode _) => RawImage(
                key: const ValueKey<String>('raster-img'),
                image: decoded,
                width: 40.0,
                height: 40.0,
              ),
            );

        final List<(String, String)> builderCases = <(String, String)>[
          ('markdown-image', 'Text ![x](a.png) end'),
          (
            'picture-element',
            'Text <picture>'
                '<source media="(prefers-color-scheme: dark)" srcset="b.png">'
                '<img src="a.png" alt="x"></picture> end',
          ),
          ('pixel-width-img', 'Text <img src="a.png" width="120" alt="x"> end'),
          (
            'percent-width-img',
            'Text <img src="a.png" width="50%" alt="x"> end',
          ),
        ];

        for (final (String label, String markdown) in builderCases) {
          await _pumpMarkdown(
            tester,
            markdown: markdown,
            viewKey: ValueKey<String>(label),
            delegates: rawImageDelegates,
            width: 400.0,
          );
          final RenderParagraph paragraph = _findOuterParagraph(tester, 'Text');
          final double baselineY = debugParagraphAlphabeticBaseline(paragraph)!;
          final RenderBox imgBox = tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('raster-img')),
          );
          final Rect rect = _rectInParagraph(paragraph, imgBox);
          expect(
            rect.bottom,
            closeTo(baselineY, 0.5),
            reason: '$label bottom should sit on the alphabetic baseline',
          );
        }

        // Default engine path (imageBuilder: null) through
        // RenderPercentSizedImage with a 50% width data-URI PNG.
        await _pumpMarkdown(
          tester,
          markdown:
              'Text <img src="$_oneByOnePngDataUri" width="50%" alt="x"> end',
          viewKey: const ValueKey<String>('engine-percent-data-uri'),
          options: const MarkdownOptions(
            resolveHtml: true,
            urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          ),
          width: 400.0,
        );
        await _decodeAllImages(tester);
        final RenderParagraph paragraph = _findOuterParagraph(tester, 'Text');
        final double baselineY = debugParagraphAlphabeticBaseline(paragraph)!;
        final RenderBox sizedBox = tester.renderObject<RenderBox>(
          find.byType(MarkdownPercentSizedImage),
        );
        final Rect rect = _rectInParagraph(paragraph, sizedBox);
        expect(rect.width, closeTo(200.0, 1.0));
        expect(
          rect.bottom,
          closeTo(baselineY, 0.5),
          reason:
              'default engine percent-sized image bottom should sit on '
              'the alphabetic baseline',
        );
      },
    );

    // Mutations: mapping bottom to lineBottom instead of baseline; mapping
    // center to cssMiddle instead of midOnBaseline; assigning lineTop and
    // lineBottom independently without growing (A, D) per box; processing
    // unequal-height aligned boxes in document order instead of tallest first;
    // or reversing document order on equal-height ties.
    testWidgets('matches Chrome layout fixture across align keywords and '
        'tallest-first top/absbottom lines', (WidgetTester tester) async {
      final ui.Image decoded = await _decodeOneByOnePng(tester);
      addTearDown(decoded.dispose);

      final Map<String, Object?> fixture = jsonDecode(
        _resolveChromeFixtureFile().readAsStringSync(),
      ) as Map<String, Object?>;
      final List<Object?> cases = fixture['cases']! as List<Object?>;
      expect(cases, isNotEmpty);

      final Set<String> seenNames = <String>{};
      final Map<String, double> baselines = <String, double>{};

      final MarkdownBuilderDelegates sizedDelegates = MarkdownBuilderDelegates(
        imageBuilder: (BuildContext _, ImageNode node) => RawImage(
          key: ValueKey<String>(node.alt),
          image: decoded,
          width: (node.width ?? 20).toDouble(),
          height: (node.height ?? 20).toDouble(),
        ),
      );

      for (final Object? entry in cases) {
        final Map<String, Object?> spec = entry! as Map<String, Object?>;
        final String name = spec['name']! as String;
        seenNames.add(name);
        // absmiddle and abscenter use a 0.5em x-height in the engine while
        // Chrome uses Ahem's 0.8em OS/2 sxHeight; pinned separately below.
        if (name == 'absmiddle' || name == 'abscenter') {
          continue;
        }

        final String? align = spec['align'] as String?;
        final int alignedW = (spec['alignedWidth']! as num).toInt();
        final int alignedH = (spec['alignedHeight']! as num).toInt();
        final String? refAlign = spec['referenceAlign'] as String?;
        final int? refW = (spec['referenceWidth'] as num?)?.toInt();
        final int? refH = (spec['referenceHeight'] as num?)?.toInt();

        final String alignedHtml = _buildImgHtml(
          src: 'a.png',
          alt: 'aligned',
          width: alignedW,
          height: alignedH,
          align: align,
        );
        final String markdown;
        if (refW != null && refH != null) {
          final String refHtml = _buildImgHtml(
            src: 'b.png',
            alt: 'reference',
            width: refW,
            height: refH,
            align: refAlign,
          );
          markdown = 'x $alignedHtml $refHtml y';
        } else {
          markdown = 'x $alignedHtml y';
        }

        await _pumpMarkdown(
          tester,
          markdown: markdown,
          viewKey: ValueKey<String>('chrome-case-$name'),
          delegates: sizedDelegates,
        );

        final RenderParagraph paragraph = _findOuterParagraph(tester, 'x');
        final double lineTop = 0.0;
        final double lineBottom = paragraph.size.height;
        final double baselineY = debugParagraphAlphabeticBaseline(paragraph)!;
        final Rect alignedRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('aligned')),
          ),
        );

        final double expectedLineTop = (spec['lineTop']! as num).toDouble();
        final double expectedLineBottom = (spec['lineBottom']! as num)
            .toDouble();
        final double expectedBaselineY = (spec['baselineY']! as num).toDouble();
        final double expectedAlignedTop = (spec['alignedImgTop']! as num)
            .toDouble();
        final double expectedAlignedBottom = (spec['alignedImgBottom']! as num)
            .toDouble();

        expect(lineTop, closeTo(expectedLineTop, 1.0), reason: '$name top');
        expect(
          lineBottom,
          closeTo(expectedLineBottom, 1.0),
          reason: '$name lineBottom',
        );
        expect(
          baselineY,
          closeTo(expectedBaselineY, 1.0),
          reason: '$name baselineY',
        );
        expect(
          alignedRect.top,
          closeTo(expectedAlignedTop, 1.0),
          reason: '$name alignedImgTop',
        );
        expect(
          alignedRect.bottom,
          closeTo(expectedAlignedBottom, 1.0),
          reason: '$name alignedImgBottom',
        );

        if (spec['referenceImgTop'] != null) {
          final Rect refRect = _rectInParagraph(
            paragraph,
            tester.renderObject<RenderBox>(
              find.byKey(const ValueKey<String>('reference')),
            ),
          );
          expect(
            refRect.top,
            closeTo((spec['referenceImgTop']! as num).toDouble(), 1.0),
            reason: '$name referenceImgTop',
          );
          expect(
            refRect.bottom,
            closeTo((spec['referenceImgBottom']! as num).toDouble(), 1.0),
            reason: '$name referenceImgBottom',
          );
        }

        baselines[name] = baselineY;
      }

      expect(
        seenNames,
        containsAll(<String>[
          'none',
          'baseline',
          'bottom',
          'top',
          'texttop',
          'absbottom',
          'middle',
          'center',
          'absmiddle',
          'abscenter',
          'upper_top',
          'unknown_foo',
          'padded_middle',
          'empty',
          'tallest_top',
          'tallest_absbottom',
          'top_then_absbottom',
          'absbottom_then_top',
          'tall_top_then_absbottom',
          'absbottom_then_tall_top',
          'equal_top_then_absbottom',
          'equal_absbottom_then_top',
        ]),
      );
      expect(
        baselines['top_then_absbottom'],
        closeTo(baselines['absbottom_then_top']!, 0.5),
        reason:
            'for unequal heights, the taller absbottom box claims the line '
            'first regardless of order',
      );
      expect(
        baselines['tall_top_then_absbottom'],
        closeTo(baselines['absbottom_then_tall_top']!, 0.5),
        reason:
            'for unequal heights, the taller top box claims the line first '
            'regardless of order',
      );
      expect(
        baselines['tall_top_then_absbottom'],
        lessThan(baselines['top_then_absbottom']! - 50.0),
        reason:
            'the taller of the two boxes decides which side of the '
            'baseline the line grows on',
      );
      expect(
        baselines['equal_top_then_absbottom'],
        closeTo(16.0, 1.0),
        reason:
            'when equal-height top and absbottom boxes tie, top appearing '
            'first claims the line and grows descent downward',
      );
      expect(
        baselines['equal_absbottom_then_top'],
        closeTo(76.0, 1.0),
        reason:
            'when equal-height absbottom and top boxes tie, absbottom '
            'appearing first claims the line and grows ascent upward',
      );
      expect(
        (baselines['equal_absbottom_then_top']! -
                baselines['equal_top_then_absbottom']!)
            .abs(),
        greaterThan(50.0),
        reason: 'equal-height ties break by document order',
      );
    });

    // Mutation: using midOnBaseline (0.0 above baseline) fails at 1.0x and
    // 1.5x, or omitting the WidgetSpan scale compensation double-scales the
    // 0.25 em raise at 1.5x.
    testWidgets('absmiddle and abscenter place midpoint 0.25 em above baseline '
        '[difference: image-x-height]', (WidgetTester tester) async {
      final ui.Image decoded = await _decodeOneByOnePng(tester);
      addTearDown(decoded.dispose);

      final MarkdownBuilderDelegates sizedDelegates = MarkdownBuilderDelegates(
        imageBuilder: (BuildContext _, ImageNode node) => RawImage(
          key: ValueKey<String>(node.alt),
          image: decoded,
          width: (node.width ?? 20).toDouble(),
          height: (node.height ?? 20).toDouble(),
        ),
      );

      for (final String align in const <String>['absmiddle', 'abscenter']) {
        for (final TextScaler scaler in const <TextScaler>[
          TextScaler.noScaling,
          TextScaler.linear(1.5),
        ]) {
          await _pumpMarkdown(
            tester,
            markdown:
                'x <img src="a.png" width="20" height="20" '
                'align="$align" alt="aligned"> '
                '<img src="b.png" width="80" height="80" alt="ref"> y',
            viewKey: ValueKey<String>('x-height-$align-$scaler'),
            delegates: sizedDelegates,
            textScaler: scaler,
          );
          final RenderParagraph paragraph = _findOuterParagraph(tester, 'x');
          final double baselineY = debugParagraphAlphabeticBaseline(paragraph)!;
          final Rect alignedRect = _rectInParagraph(
            paragraph,
            tester.renderObject<RenderBox>(
              find.byKey(const ValueKey<String>('aligned')),
            ),
          );
          final double expectedRaise = 0.25 * scaler.scale(20.0);
          expect(
            baselineY - alignedRect.center.dy,
            closeTo(expectedRaise, 0.5),
            reason:
                '$align at $scaler should place image midpoint '
                '$expectedRaise px above baseline',
          );
        }
      }
    });

    // Mutations: running the probe unconditionally whenever WidgetSpans exist,
    // or classifying bottom as lineBottom instead of baseline.
    testWidgets('line-box probe runs only for top and absbottom paragraphs', (
      WidgetTester tester,
    ) async {
      final ui.Image decoded = await _decodeOneByOnePng(tester);
      addTearDown(decoded.dispose);

      expect(
        inlineMediaVAlignOf('left', resolveHtml: true),
        InlineMediaVAlign.baseline,
      );
      expect(
        inlineMediaVAlignOf('right', resolveHtml: true),
        InlineMediaVAlign.baseline,
      );
      expect(
        inlineMediaVAlignOf('top', resolveHtml: false),
        InlineMediaVAlign.baseline,
      );

      final MarkdownBuilderDelegates sizedDelegates = MarkdownBuilderDelegates(
        imageBuilder: (BuildContext _, ImageNode node) => RawImage(
          image: decoded,
          width: (node.width ?? 20).toDouble(),
          height: (node.height ?? 20).toDouble(),
        ),
      );

      final List<(String, String)> zeroProbeCases = <(String, String)>[
        ('plain-text', 'Plain text with no images.'),
        ('default-markdown-img', 'Text ![x](a.png) end'),
        for (final String align in const <String>[
          'baseline',
          'bottom',
          'texttop',
          'middle',
          'center',
          'absmiddle',
          'abscenter',
          'foo',
          '',
        ])
          (
            'align-$align',
            'Text <img src="a.png" width="20" height="20" '
                'align="$align" alt="a"> end',
          ),
      ];

      for (final (String label, String markdown) in zeroProbeCases) {
        debugResetLineBoxProbeLayoutCount();
        await _pumpMarkdown(
          tester,
          markdown: markdown,
          viewKey: ValueKey<String>('probe-zero-$label'),
          delegates: sizedDelegates,
        );
        expect(
          debugLineBoxProbeLayoutCount,
          0,
          reason: '$label must not trigger a line-box probe layout',
        );
      }

      for (final String align in const <String>['top', 'absbottom']) {
        debugResetLineBoxProbeLayoutCount();
        await _pumpMarkdown(
          tester,
          markdown:
              'Text <img src="a.png" width="20" height="20" '
              'align="$align" alt="a"> end',
          viewKey: ValueKey<String>('probe-one-$align'),
          delegates: sizedDelegates,
        );
        expect(
          debugLineBoxProbeLayoutCount,
          1,
          reason: '$align must trigger exactly one line-box probe layout',
        );
      }
    });

    // Mutation: RenderPercentSizedImage.computeDistanceToActualBaseline
    // returning null instead of forwarding its child's baseline lifts the
    // placeholder card's title text above the surrounding line's baseline.
    testWidgets('alt-text placeholder card aligns its text baseline with the '
        'surrounding line', (WidgetTester tester) async {
      final List<(String, String, String)> cases = <(String, String, String)>[
        (
          'local-missing',
          'Hello ![alt words](missing-local.png) world',
          'alt words',
        ),
        (
          'blocked-remote',
          'Hello ![blocked alt](https://example.com/pic.png) world',
          'blocked alt',
        ),
      ];

      for (final (String label, String markdown, String altText) in cases) {
        await _pumpMarkdown(
          tester,
          markdown: markdown,
          viewKey: ValueKey<String>('alt-card-$label'),
          delegates: const MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.block,
          ),
        );
        final RenderParagraph outerParagraph = _findOuterParagraph(
          tester,
          'Hello',
        );
        final Finder titleRichText = find.descendant(
          of: find.text(altText),
          matching: find.byType(RichText),
        );
        expect(titleRichText, findsOneWidget);
        final RenderParagraph titleParagraph = tester
            .renderObject<RenderParagraph>(titleRichText);

        final double lineBaselineGlobalY = outerParagraph
            .localToGlobal(
              Offset(0.0, debugParagraphAlphabeticBaseline(outerParagraph)!),
            )
            .dy;
        final double cardTitleBaselineGlobalY = titleParagraph
            .localToGlobal(
              Offset(0.0, debugParagraphAlphabeticBaseline(titleParagraph)!),
            )
            .dy;

        expect(
          cardTitleBaselineGlobalY,
          closeTo(lineBaselineGlobalY, 1.0),
          reason:
              '$label alt-text card baseline should match surrounding '
              'paragraph baseline',
        );
      }
    });

    // Mutation: forwarding RenderPercentSizedImage.computeDryBaseline directly
    // to RenderImage, or running ChildLayoutHelper.getDryBaseline during
    // horizontal intrinsic width queries on WidgetSpans with no dry baseline,
    // throws a FlutterError in table cells and dry layout.
    testWidgets(
      'baseline-aligned inline images support table intrinsic widths and dry '
      'layout without computeDryBaseline errors',
      (WidgetTester tester) async {
        _clearImageCache();
        addTearDown(_clearImageCache);

        // Raster data-URI image inside a GFM table cell (RenderPercentSizedImage
        // wrapping RenderImage).
        await _pumpMarkdown(
          tester,
          markdown:
              '| Col |\n| --- |\n| <img src="$_oneByOnePngDataUri" '
              'width="40" height="40" alt="pic"> |\n',
          viewKey: const ValueKey<String>('table-data-uri-image'),
          options: const MarkdownOptions(
            resolveHtml: true,
            urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          ),
          width: 400.0,
        );
        await _decodeAllImages(tester);
        expect(tester.takeException(), isNull);

        final RenderBox percentBox = tester.renderObject<RenderBox>(
          find.byType(MarkdownPercentSizedImage),
        );
        expect(
          percentBox.getDryBaseline(
            const BoxConstraints(maxWidth: 400.0),
            TextBaseline.alphabetic,
          ),
          isNull,
        );

        final RenderParagraph cellParagraph = tester
            .renderObject<RenderParagraph>(
              find.byWidgetPredicate(
                (Widget widget) =>
                    widget is RichText &&
                    widget.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('\uFFFC'),
              ),
            );
        expect(
          cellParagraph.getMaxIntrinsicWidth(double.infinity),
          greaterThanOrEqualTo(40.0),
        );
        expect(
          cellParagraph.getDryLayout(const BoxConstraints(maxWidth: 400.0)),
          isNot(Size.zero),
        );

        // Childless SizedBox returned by a custom imageBuilder inside a table
        // cell (no RenderPercentSizedImage wrapper).
        await _pumpMarkdown(
          tester,
          markdown: '| A | B |\n| - | - |\n| ![x](a.png) | text |\n',
          viewKey: const ValueKey<String>('table-sizedbox-builder'),
          delegates: MarkdownBuilderDelegates(
            imageBuilder: (BuildContext _, ImageNode _) =>
                const SizedBox(width: 120.0, height: 24.0),
          ),
          width: 400.0,
        );
        expect(tester.takeException(), isNull);
        final RenderParagraph builderCellParagraph = tester
            .renderObject<RenderParagraph>(
              find.byWidgetPredicate(
                (Widget widget) =>
                    widget is RichText &&
                    widget.text
                        .toPlainText(includeSemanticsLabels: false)
                        .contains('\uFFFC'),
              ),
            );
        expect(
          builderCellParagraph.getMaxIntrinsicWidth(double.infinity),
          greaterThanOrEqualTo(120.0),
        );
        expect(
          builderCellParagraph.getDryLayout(
            const BoxConstraints(maxWidth: 400.0),
          ),
          isNot(Size.zero),
        );

        // Alt-text placeholder card inside a table cell.
        await _pumpMarkdown(
          tester,
          markdown: '| Col |\n| --- |\n| ![missing alt](missing.png) |\n',
          viewKey: const ValueKey<String>('table-placeholder-card'),
          width: 400.0,
        );
        expect(tester.takeException(), isNull);
      },
    );

    // Mutation: restoring `if (!_inPerformLayout) { return logicalDims; }` in
    // _SafeRenderParagraph.layoutInlineChildren skips line-box resolution on
    // dry layout and vertical intrinsics, measuring 104 instead of 84 for the
    // 40x40 top + 80x80 baseline line and 180 instead of 120 for the 80x80 top
    // + 120x120 absbottom line.
    testWidgets(
      'dry layout and vertical intrinsics match real layout for top and '
      'absbottom paragraphs and table cells',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        final List<(String, String)> paragraphCases = <(String, String)>[
          (
            'top-20-beside-80',
            'x <img src="a.png" width="20" height="20" align="top" '
                'alt="aligned"> <img src="b.png" width="80" height="80" '
                'alt="ref"> y',
          ),
          (
            'top-40-beside-80',
            'x <img src="a.png" width="40" height="40" align="top" '
                'alt="aligned"> <img src="b.png" width="80" height="80" '
                'alt="ref"> y',
          ),
          (
            'top-80-beside-absbottom-120',
            'x <img src="a.png" width="80" height="80" align="top" '
                'alt="aligned"> <img src="b.png" width="120" height="120" '
                'align="absbottom" alt="ref"> y',
          ),
        ];

        for (final (String label, String markdown) in paragraphCases) {
          await _pumpMarkdown(
            tester,
            markdown: markdown,
            viewKey: ValueKey<String>('dry-intrinsics-$label'),
            delegates: sizedDelegates,
            width: 800.0,
          );
          final RenderParagraph paragraph = _findOuterParagraph(tester, 'x');
          final double realHeight = paragraph.size.height;
          expect(
            paragraph
                .getDryLayout(const BoxConstraints(maxWidth: 800.0))
                .height,
            closeTo(realHeight, 0.5),
            reason: '$label dry layout height should match real height',
          );
          expect(
            paragraph.getMinIntrinsicHeight(800.0),
            closeTo(realHeight, 0.5),
            reason: '$label min intrinsic height should match real height',
          );
          expect(
            paragraph.getMaxIntrinsicHeight(800.0),
            closeTo(realHeight, 0.5),
            reason: '$label max intrinsic height should match real height',
          );
        }

        // GFM table cell holding a top image beside an 80x80 baseline image.
        await _pumpMarkdown(
          tester,
          markdown:
              '| Col |\n'
              '| --- |\n'
              '| x <img src="a.png" width="40" height="40" align="top" '
              'alt="aligned"> <img src="b.png" width="80" height="80" '
              'alt="ref"> y |\n',
          viewKey: const ValueKey<String>('dry-table-cell-top'),
          delegates: sizedDelegates,
          width: 800.0,
        );
        final RenderParagraph cellParagraph = _findOuterParagraph(tester, 'x');
        expect(
          cellParagraph
              .getDryLayout(
                BoxConstraints.tightFor(width: cellParagraph.size.width),
              )
              .height,
          closeTo(cellParagraph.size.height, 0.5),
          reason: 'table cell dry layout height should match real height',
        );
        expect(
          cellParagraph.getMinIntrinsicHeight(cellParagraph.size.width),
          closeTo(cellParagraph.size.height, 0.5),
          reason: 'table cell min intrinsic height should match real height',
        );
        expect(
          cellParagraph.getMaxIntrinsicHeight(cellParagraph.size.width),
          closeTo(cellParagraph.size.height, 0.5),
          reason: 'table cell max intrinsic height should match real height',
        );
      },
    );

    // Mutation: reading _resolvedBaselineOffset in
    // RenderInlineMediaBaselineBox.computeDryBaseline returns 116 instead of 16
    // for lineTop (and -84 instead of 16 for lineBottom), and passing
    // commit: true from the dry path overwrites _resolvedBaselineOffset when
    // querying getDryLayout at a narrower width.
    testWidgets(
      'dry baseline matches real baseline and dry layout does not mutate '
      'resolved offsets',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        await _pumpMarkdown(
          tester,
          markdown:
              'x <img src="a.png" width="80" height="80" align="top" '
              'alt="aligned"> <img src="b.png" width="120" height="120" '
              'align="absbottom" alt="ref"> y',
          viewKey: const ValueKey<String>('dry-baseline-top-absbottom'),
          delegates: sizedDelegates,
          width: 800.0,
        );

        final RenderParagraph paragraph = _findOuterParagraph(tester, 'x');
        final Size realSize = paragraph.size;
        final double realBaseline = debugParagraphAlphabeticBaseline(
          paragraph,
        )!;
        final RenderInlineMediaBaselineBox alignedBox = _findMediaBaselineBox(
          tester,
          const ValueKey<String>('aligned'),
        );
        final double realAlignedBaseline = _mediaActualBaseline(alignedBox)!;

        expect(
          paragraph.getDryBaseline(
            const BoxConstraints(maxWidth: 800.0),
            TextBaseline.alphabetic,
          ),
          closeTo(realBaseline, 0.5),
          reason: 'paragraph dry baseline should match real baseline',
        );
        expect(
          alignedBox.getDryBaseline(
            const BoxConstraints(maxWidth: 800.0),
            TextBaseline.alphabetic,
          ),
          closeTo(16.0, 0.5),
          reason:
              'RenderInlineMediaBaselineBox.computeDryBaseline must return '
              'the font-metric fallback rather than _resolvedBaselineOffset',
        );

        // Query dry layout at a width where the two images wrap onto separate
        // lines, then confirm the real paragraph and media box are unchanged.
        final Size narrowDry = paragraph.getDryLayout(
          const BoxConstraints(maxWidth: 140.0),
        );
        expect(narrowDry.height, greaterThan(realSize.height + 50.0));
        expect(paragraph.size, equals(realSize));
        expect(
          debugParagraphAlphabeticBaseline(paragraph),
          closeTo(realBaseline, 0.5),
        );
        expect(
          _mediaActualBaseline(alignedBox),
          closeTo(realAlignedBaseline, 0.5),
          reason: 'dry layout must not mutate _resolvedBaselineOffset',
        );

        // Also check lineBottom computeDryBaseline ignores resolved offsets:
        // a 120px top image grows descent to 104, giving the 20px absbottom
        // box a resolved offset of -84 while its dry fallback is 20 - 4 = 16.
        await _pumpMarkdown(
          tester,
          markdown:
              'x <img src="a.png" width="120" height="120" align="top" '
              'alt="tall-top"> <img src="b.png" width="20" height="20" '
              'align="absbottom" alt="small-bottom"> y',
          viewKey: const ValueKey<String>('dry-baseline-linebottom-fallback'),
          delegates: sizedDelegates,
          width: 800.0,
        );
        final RenderInlineMediaBaselineBox bottomBox = _findMediaBaselineBox(
          tester,
          const ValueKey<String>('small-bottom'),
        );
        expect(_mediaActualBaseline(bottomBox), lessThan(0.0));
        expect(
          bottomBox.getDryBaseline(
            const BoxConstraints(maxWidth: 800.0),
            TextBaseline.alphabetic,
          ),
          closeTo(16.0, 0.5),
          reason:
              'lineBottom computeDryBaseline must return drySize.height - '
              'descent rather than _resolvedBaselineOffset',
        );
      },
    );

    // Mutation: removing `_resolvedBaselineOffset = null` from the textScaler
    // or textStyle setter on RenderInlineMediaBaselineBox leaves the stale
    // resolved offset active until a subsequent paragraph probe overwrites it.
    testWidgets(
      'updating textScaler or textStyle clears stale line-box baseline offset '
      'and matches a fresh pump',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        const String markdown =
            'x <img src="a.png" width="20" height="20" align="top" '
            'alt="aligned"> <img src="b.png" width="80" height="80" '
            'alt="ref"> y';

        await _pumpMarkdown(
          tester,
          markdown: markdown,
          viewKey: const ValueKey<String>('stale-top'),
          delegates: sizedDelegates,
          textScaler: TextScaler.noScaling,
        );
        await _pumpMarkdown(
          tester,
          markdown: markdown,
          viewKey: const ValueKey<String>('stale-top'),
          delegates: sizedDelegates,
          textScaler: const TextScaler.linear(1.5),
        );

        final RenderParagraph rePumpedParagraph = _findOuterParagraph(
          tester,
          'x',
        );
        final double rePumpedBaseline = debugParagraphAlphabeticBaseline(
          rePumpedParagraph,
        )!;
        final Rect rePumpedRect = _rectInParagraph(
          rePumpedParagraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('aligned')),
          ),
        );

        // Verify that changing textScaler and textStyle immediately clears the
        // cached line-box offset back to the font-metric fallback.
        final RenderInlineMediaBaselineBox mediaBox = _findMediaBaselineBox(
          tester,
          const ValueKey<String>('aligned'),
        );
        expect(_mediaActualBaseline(mediaBox), greaterThan(50.0));
        mediaBox.textScaler = const TextScaler.linear(2.0);
        expect(
          _mediaActualBaseline(mediaBox),
          closeTo(16.0, 0.5),
          reason: 'textScaler setter must clear _resolvedBaselineOffset',
        );
        await tester.pump();

        expect(_mediaActualBaseline(mediaBox), greaterThan(50.0));
        mediaBox.textStyle = const TextStyle(
          fontFamily: 'Ahem',
          fontSize: 10.0,
          height: 1.0,
        );
        expect(
          _mediaActualBaseline(mediaBox),
          closeTo(8.0, 0.5),
          reason: 'textStyle setter must clear _resolvedBaselineOffset',
        );

        // Compare against a fresh view pumped directly at 1.5x scaling.
        await _pumpMarkdown(
          tester,
          markdown: markdown,
          viewKey: const ValueKey<String>('fresh-top-15'),
          delegates: sizedDelegates,
          textScaler: const TextScaler.linear(1.5),
        );
        final RenderParagraph freshParagraph = _findOuterParagraph(tester, 'x');
        final double freshBaseline = debugParagraphAlphabeticBaseline(
          freshParagraph,
        )!;
        final Rect freshRect = _rectInParagraph(
          freshParagraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('aligned')),
          ),
        );
        expect(rePumpedBaseline, closeTo(freshBaseline, 0.5));
        expect(rePumpedRect.top, closeTo(freshRect.top, 0.5));
        expect(rePumpedRect.bottom, closeTo(freshRect.bottom, 0.5));
      },
    );

    // Mutation: deleting the `if (lineCount > 1)` slot-assignment block in
    // _resolveLineBoxDimensions leaves every placeholder on line 0, pushing
    // the second-line top image 64 px below its line top and shifting the
    // third-line text 20 px above its absbottom image bottom.
    testWidgets(
      'multi-line top and absbottom images align to their own wrapped lines',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        // At width 200 with Ahem 20 (20 px per character):
        // Line 0: "aaaa bbbb" (180 px, height 20 -> 0..20)
        // Line 1: "c " + 40x40 top + " " + 80x80 baseline (180 px, height 84 -> 20..104)
        // Line 2: "eeee " + 40x40 absbottom + " f" (180 px, height 40 -> 104..144)
        await _pumpMarkdown(
          tester,
          markdown:
              'aaaa bbbb c '
              '<img src="a.png" width="40" height="40" align="top" '
              'alt="top-img"> '
              '<img src="b.png" width="80" height="80" alt="ref-img"> '
              'eeee '
              '<img src="c.png" width="40" height="40" align="absbottom" '
              'alt="bot-img"> f',
          viewKey: const ValueKey<String>('multiline-top-absbottom'),
          delegates: sizedDelegates,
          width: 200.0,
        );

        final RenderParagraph paragraph = _findOuterParagraph(tester, 'aaaa');
        final String plainText = paragraph.text.toPlainText(
          includeSemanticsLabels: false,
        );
        final int aIdx = plainText.indexOf('aaaa');
        final int cIdx = plainText.indexOf('c');
        final int eIdx = plainText.indexOf('eeee');
        expect(aIdx, greaterThanOrEqualTo(0));
        expect(cIdx, greaterThan(aIdx));
        expect(eIdx, greaterThan(cIdx));

        final ui.TextBox line0Box = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: aIdx, extentOffset: aIdx + 4),
            )
            .first;
        final ui.TextBox line1TextBox = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: cIdx, extentOffset: cIdx + 1),
            )
            .first;
        final ui.TextBox line2TextBox = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: eIdx, extentOffset: eIdx + 4),
            )
            .first;

        final Rect topRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('top-img')),
          ),
        );
        final Rect refRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('ref-img')),
          ),
        );
        final Rect botRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('bot-img')),
          ),
        );

        expect(
          topRect.top,
          closeTo(line0Box.bottom, 0.5),
          reason: 'second-line top image must sit at line 1 top',
        );
        expect(
          topRect.top,
          closeTo(refRect.top, 0.5),
          reason: 'second-line top image must share line 1 top with 80x80 ref',
        );
        expect(
          botRect.top,
          closeTo(line1TextBox.bottom, 0.5),
          reason: 'third-line absbottom image must start at line 2 top',
        );
        expect(
          botRect.bottom,
          closeTo(paragraph.size.height, 0.5),
          reason: 'third-line absbottom image must reach line 2 bottom',
        );
        expect(
          line2TextBox.bottom,
          closeTo(botRect.bottom, 0.5),
          reason: 'third-line text descent must align with absbottom bottom',
        );
        expect(
          botRect.top,
          greaterThan(topRect.bottom),
          reason: 'top and absbottom images must occupy distinct lines',
        );
      },
    );

    // Mutation: returning the resolved dimensions unpermuted from the
    // resolved-dimensions branch of layoutInlineChildren in an RTL paragraph
    // holding line-box aligned images gives each slot the other image's width
    // and moves both images horizontally off their baseline-aligned places.
    testWidgets(
      'RTL paragraph with top and absbottom images runs RTL permutation and '
      'places both boxes accurately',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        await _pumpMarkdown(
          tester,
          markdown:
              'א <img src="a.png" width="20" height="20" align="top" '
              'alt="top-img"> ב <img src="b.png" width="60" height="40" '
              'align="absbottom" alt="bot-img"> ג',
          viewKey: const ValueKey<String>('rtl-top-absbottom'),
          delegates: sizedDelegates,
          textDirection: TextDirection.rtl,
          width: 800.0,
        );

        final RenderParagraph paragraph = _findOuterParagraph(tester, 'א');
        expect(
          debugRtlPlaceholderProbeCount(paragraph),
          greaterThanOrEqualTo(1),
          reason: 'RTL paragraph with two images must run the RTL probe',
        );

        final Rect topRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('top-img')),
          ),
        );
        final Rect botRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('bot-img')),
          ),
        );

        expect(
          topRect.top,
          closeTo(0.0, 1.0),
          reason: 'RTL top image must sit at the line top',
        );
        expect(
          botRect.bottom,
          closeTo(paragraph.size.height, 1.0),
          reason: 'RTL absbottom image must sit at the line bottom',
        );
        expect(
          topRect.left,
          greaterThan(botRect.right),
          reason:
              'first logical image must lie visually to the right of the '
              'second image in RTL',
        );
        expect(
          paragraph.getDryLayout(const BoxConstraints(maxWidth: 800.0)).height,
          closeTo(paragraph.size.height, 0.5),
          reason: 'RTL dry layout height must match real height',
        );

        // The horizontal placement of each image matches the same paragraph
        // with both images on the baseline, so the permuted slot widths land
        // on the right placeholders.
        final double topLeft = topRect.left;
        final double botLeft = botRect.left;
        await _pumpMarkdown(
          tester,
          markdown:
              'א <img src="a.png" width="20" height="20" '
              'alt="top-img"> ב <img src="b.png" width="60" height="40" '
              'alt="bot-img"> ג',
          viewKey: const ValueKey<String>('rtl-baseline-reference'),
          delegates: sizedDelegates,
          textDirection: TextDirection.rtl,
          width: 800.0,
        );
        final RenderParagraph reference = _findOuterParagraph(tester, 'א');
        expect(
          _rectInParagraph(
            reference,
            tester.renderObject<RenderBox>(
              find.byKey(const ValueKey<String>('top-img')),
            ),
          ).left,
          closeTo(topLeft, 0.5),
          reason:
              'RTL top image keeps the horizontal place it has on the baseline',
        );
        expect(
          _rectInParagraph(
            reference,
            tester.renderObject<RenderBox>(
              find.byKey(const ValueKey<String>('bot-img')),
            ),
          ).left,
          closeTo(botLeft, 0.5),
          reason:
              'RTL absbottom image keeps the horizontal place it has on the '
              'baseline',
        );
      },
    );

    // Mutation: changing `align: node.align` to `align: null` in the
    // PictureInlineNode branch of inline_renderer.dart drops align="top" to
    // baseline (moving picture top from 0 to 60 and probe count from 1 to 0).
    testWidgets(
      'picture element with align="top" under resolveHtml aligns to line top',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        debugResetLineBoxProbeLayoutCount();
        await _pumpMarkdown(
          tester,
          markdown:
              'Text <picture>'
              '<source media="(prefers-color-scheme: dark)" srcset="b.png">'
              '<img src="a.png" width="20" height="20" align="top" alt="pic">'
              '</picture> '
              '<img src="c.png" width="80" height="80" alt="ref"> end',
          viewKey: const ValueKey<String>('picture-align-top-resolve'),
          options: const MarkdownOptions(resolveHtml: true),
          delegates: sizedDelegates,
        );

        expect(
          debugLineBoxProbeLayoutCount,
          1,
          reason: 'picture with align="top" must trigger one line-box probe',
        );
        final RenderParagraph paragraph = _findOuterParagraph(tester, 'Text');
        final Rect picRect = _rectInParagraph(
          paragraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('pic')),
          ),
        );
        expect(
          picRect.top,
          closeTo(0.0, 0.5),
          reason: 'picture top must sit at the line top',
        );
      },
    );

    // Mutation: forwarding `align: node.align` in the PictureInlineNode else
    // branch and ignoring `resolveHtml` in inlineMediaVAlignOf places the
    // picture at the line top (probe count 1) instead of on the baseline.
    testWidgets(
      'picture element without resolveHtml falls back to baseline alignment',
      (WidgetTester tester) async {
        final ui.Image decoded = await _decodeOneByOnePng(tester);
        addTearDown(decoded.dispose);

        final MarkdownBuilderDelegates sizedDelegates =
            MarkdownBuilderDelegates(
              imageBuilder: (BuildContext _, ImageNode node) => RawImage(
                key: ValueKey<String>(node.alt),
                image: decoded,
                width: (node.width ?? 20).toDouble(),
                height: (node.height ?? 20).toDouble(),
              ),
            );

        debugResetLineBoxProbeLayoutCount();
        await _pumpMarkdown(
          tester,
          markdown:
              'Text <picture>'
              '<source media="(prefers-color-scheme: dark)" srcset="b.png">'
              '<img src="a.png" width="20" height="20" align="top" alt="pic">'
              '</picture> '
              '<img src="c.png" width="80" height="80" alt="ref"> end',
          viewKey: const ValueKey<String>('picture-no-resolve-parsed'),
          options: const MarkdownOptions(),
          delegates: sizedDelegates,
        );

        expect(
          debugLineBoxProbeLayoutCount,
          0,
          reason: 'picture without resolveHtml must not trigger a probe',
        );
        final RenderParagraph parsedParagraph = _findOuterParagraph(
          tester,
          'Text',
        );
        final double parsedBaseline = debugParagraphAlphabeticBaseline(
          parsedParagraph,
        )!;
        final Rect parsedPicRect = _rectInParagraph(
          parsedParagraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('pic')),
          ),
        );
        expect(
          parsedPicRect.bottom,
          closeTo(parsedBaseline, 0.5),
          reason: 'parsed picture without resolveHtml must sit on baseline',
        );

        // Pre-built document with resolveHtml: false carrying a
        // PictureInlineNode whose align is explicitly 'top' exercises the
        // renderer's PictureInlineNode else branch directly.
        const MarkdownDocument doc = MarkdownDocument(
          source: '',
          options: MarkdownOptions(),
          blocks: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p-picture-no-resolve',
              children: <MarkdownInlineNode>[
                TextNode('Text '),
                PictureInlineNode(
                  lightSource: 'a.png',
                  darkSource: 'b.png',
                  alt: 'pic',
                  width: 20,
                  height: 20,
                  align: 'top',
                ),
                TextNode(' '),
                ImageNode(
                  destination: 'c.png',
                  alt: 'ref',
                  width: 80,
                  height: 80,
                ),
                TextNode(' end'),
              ],
            ),
          ],
        );

        debugResetLineBoxProbeLayoutCount();
        await _pumpDocument(
          tester,
          document: doc,
          viewKey: const ValueKey<String>('picture-no-resolve-doc'),
          delegates: sizedDelegates,
        );
        expect(
          debugLineBoxProbeLayoutCount,
          0,
          reason:
              'PictureInlineNode with resolveHtml: false must not trigger a '
              'probe even when align is set on the AST node',
        );
        final RenderParagraph docParagraph = _findOuterParagraph(
          tester,
          'Text',
        );
        final double docBaseline = debugParagraphAlphabeticBaseline(
          docParagraph,
        )!;
        final Rect docPicRect = _rectInParagraph(
          docParagraph,
          tester.renderObject<RenderBox>(
            find.byKey(const ValueKey<String>('pic')),
          ),
        );
        expect(
          docPicRect.bottom,
          closeTo(docBaseline, 0.5),
          reason:
              'PictureInlineNode with resolveHtml: false must sit on the '
              'baseline',
        );
      },
    );
  });
}
