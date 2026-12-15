import 'dart:async' show Completer;
import 'dart:convert' show base64Encode;
import 'dart:io' show zlib;
import 'dart:typed_data' show ByteData, BytesBuilder, Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show ParagraphNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/image_sizing.dart'
    show
        MarkdownImageAttributes,
        MarkdownImagePlaceholderBox,
        MarkdownPercentSizedImage,
        RenderPercentSizedImage,
        isMarkdownFillFormDestination,
        resolveMarkdownImageAttributes;

final Map<(int, int), Uint8List> _pngCache = <(int, int), Uint8List>{};

Uint8List _makePngBytes(int width, int height) {
  final (int, int) key = (width, height);
  final Uint8List? cached = _pngCache[key];
  if (cached != null) {
    return cached;
  }
  final int stride = 1 + ((width + 7) >> 3);
  final Uint8List raw = Uint8List(height * stride);
  final List<int> compressed = zlib.encode(raw);

  int crc32(List<int> type, List<int> data) {
    int crc = 0xFFFFFFFF;
    for (final int byte in type) {
      crc ^= byte;
      for (int k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    for (final int byte in data) {
      crc ^= byte;
      for (int k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  void writeUint32(BytesBuilder out, int value) {
    out.add(<int>[
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ]);
  }

  void writeChunk(BytesBuilder out, String typeName, List<int> data) {
    final List<int> type = typeName.codeUnits;
    writeUint32(out, data.length);
    out.add(type);
    out.add(data);
    writeUint32(out, crc32(type, data));
  }

  final BytesBuilder out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ByteData ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 1)
    ..setUint8(9, 0)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  writeChunk(out, 'IDAT', compressed);
  writeChunk(out, 'IEND', const <int>[]);
  final Uint8List bytes = out.toBytes();
  _pngCache[key] = bytes;
  return bytes;
}

String _makePngDataUri(int width, int height) =>
    'data:image/png;base64,${base64Encode(_makePngBytes(width, height))}';

void _clearImageCache() {
  imageCache
    ..clear()
    ..clearLiveImages();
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

final class _ControlledImageProvider
    extends ImageProvider<_ControlledImageProvider> {
  const _ControlledImageProvider(this.completer);

  final OneFrameImageStreamCompleter completer;

  @override
  Future<_ControlledImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture<_ControlledImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _ControlledImageProvider key,
    ImageDecoderCallback decode,
  ) => completer;
}

Future<({RenderPercentSizedImage box, Future<void> Function() completeDecode})>
_pumpControlledBox(
  WidgetTester tester, {
  required ImageNode node,
  required Uint8List bytes,
  required double maxWidth,
  MarkdownThemeData? theme,
}) async {
  _clearImageCache();
  addTearDown(_clearImageCache);
  final Completer<ImageInfo> pending = Completer<ImageInfo>();
  final OneFrameImageStreamCompleter stream = OneFrameImageStreamCompleter(
    pending.future,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                key: UniqueKey(),
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: sizeMarkdownImage(
                  node,
                  Image(
                    image: _ControlledImageProvider(stream),
                    fit: markdownImageFit(node),
                  ),
                  theme: theme,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);
  final RenderPercentSizedImage box = tester
      .renderObject<RenderPercentSizedImage>(
        find.byType(MarkdownPercentSizedImage),
      );
  return (
    box: box,
    completeDecode: () async {
      final ui.Image decoded = await tester.runAsync(() async {
        final ui.Codec codec = await ui.instantiateImageCodec(bytes);
        try {
          final ui.FrameInfo frame = await codec.getNextFrame();
          return frame.image;
        } finally {
          codec.dispose();
        }
      }) as ui.Image;
      pending.complete(ImageInfo(image: decoded));
      await tester.pump();
    },
  );
}

Future<RenderPercentSizedImage> _pumpSizedBox(
  WidgetTester tester, {
  required ImageNode node,
  required Uint8List bytes,
  required double maxWidth,
  MarkdownThemeData? theme,
}) async {
  _clearImageCache();
  addTearDown(_clearImageCache);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                key: UniqueKey(),
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: sizeMarkdownImage(
                  node,
                  Image.memory(
                    Uint8List.fromList(bytes),
                    fit: markdownImageFit(node),
                  ),
                  theme: theme,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _decodeAllImages(tester);
  expect(tester.takeException(), isNull);
  return tester.renderObject<RenderPercentSizedImage>(
    find.byType(MarkdownPercentSizedImage),
  );
}

Future<RenderPercentSizedImage> _pumpBuilderBox(
  WidgetTester tester, {
  required ImageNode node,
  required Widget child,
  required double maxWidth,
  MarkdownThemeData? theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                key: UniqueKey(),
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: sizeMarkdownImage(node, child, theme: theme),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);
  return tester.renderObject<RenderPercentSizedImage>(
    find.byType(MarkdownPercentSizedImage),
  );
}

void _expectSizeAndDryLayout(
  RenderPercentSizedImage box,
  Size expected,
  double maxWidth, {
  String? reason,
}) {
  expect(box.size.width, closeTo(expected.width, 1e-2), reason: reason);
  expect(box.size.height, closeTo(expected.height, 1e-2), reason: reason);
  final Size dry = box.getDryLayout(BoxConstraints(maxWidth: maxWidth));
  expect(dry.width, closeTo(box.size.width, 1e-6), reason: reason);
  expect(dry.height, closeTo(box.size.height, 1e-6), reason: reason);
  expect(
    box.getMinIntrinsicHeight(maxWidth),
    closeTo(box.size.height, 1e-6),
    reason: reason,
  );
  expect(
    box.getMaxIntrinsicHeight(maxWidth),
    closeTo(box.size.height, 1e-6),
    reason: reason,
  );
  expect(box.getMinIntrinsicWidth(double.infinity), 0.0, reason: reason);
}

void main() {
  group('markdownImageFit', () {
    test('returns BoxFit.contain for Markdown, HTML, relative, and fill-form nodes', () {
      // Mutation that must fail this test: returning a fit other than
      // BoxFit.contain (such as BoxFit.fill or BoxFit.scaleDown) from
      // markdownImageFit.
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '![md](img/a.png)\n\n'
        'Text <img src="img/b.png" width="300" height="200">\n\n'
        'Text <img src="https://example.invalid/c.png" width="300" height="200">\n',
        options: const MarkdownOptions.github(),
      );
      final List<ImageNode> parsedNodes = <ImageNode>[];
      for (final MarkdownBlockNode block in doc.blocks) {
        if (block is ParagraphNode) {
          for (final MarkdownInlineNode inline in block.children) {
            if (inline is ImageNode) {
              parsedNodes.add(inline);
            }
          }
        }
      }
      expect(parsedNodes, hasLength(3));
      for (final ImageNode node in parsedNodes) {
        expect(markdownImageFit(node), BoxFit.contain);
      }

      const List<ImageNode> manualNodes = <ImageNode>[
        ImageNode(destination: 'img/x.png', alt: 'relative'),
        ImageNode(
          destination: 'https://example.invalid/x.png',
          alt: 'external',
          widthText: '300',
          heightText: '200',
        ),
        ImageNode(
          destination: 'https://github.com/user-attachments/assets/abc',
          alt: 'attachment',
          widthText: '300',
          heightText: '200',
        ),
      ];
      for (final ImageNode node in manualNodes) {
        expect(markdownImageFit(node), BoxFit.contain);
      }
    });
  });

  group('isMarkdownFillFormDestination', () {
    test('classifies destinations under GitHub literal case-sensitive host and path rules', () {
      // Mutations that must fail this test:
      // - deciding by http(s) scheme alone (github.com raw returns true);
      // - lower-casing the host via Uri.parse(...).host (GitHub.com returns
      //   false);
      // - case-folding the path (USER-ATTACHMENTS returns true);
      // - accepting bare /user-attachments/assets or an empty trailing
      //   segment;
      // - failing to strip :443 port before comparing github.com
      //   (github.com:443 returns true);
      // - omitting backslash (0x5C) as an authority terminator;
      // - deleting the empty-hostPort check (user@/ throws RangeError);
      // - deleting the bracketed-host branch ([]/ and [::1]junk/ return true);
      // - deleting the empty-host check (:443/ returns true).
      const List<String> fillFormDestinations = <String>[
        'https://example.invalid/x.png',
        'http://example.invalid/x.png',
        'https://raw.githubusercontent.com/o/r/main/x.png',
        'https://gist.githubusercontent.com/o/1/raw/x.png',
        'https://api.github.com/x.png',
        'https://github.com.example.invalid/x.png',
        'https://GitHub.com/x.png',
        'https://github.com/user-attachments/assets/abc',
        'https://github.com:443/user-attachments/assets/abc',
        'http://github.com/user-attachments/assets/abc',
        'https://github.com/user-attachments/assets/abc?raw=1',
        'https://[::1]/x.png',
        'https://[::1]:8080/x.png',
        r'https://example.invalid\@github.com/x.png',
      ];
      for (final String destination in fillFormDestinations) {
        expect(
          isMarkdownFillFormDestination(destination),
          isTrue,
          reason: 'expected fill form for $destination',
        );
      }

      const List<String> nonFillDestinations = <String>[
        'img/x.png',
        '/img/x.png',
        '//example.invalid/x.png',
        'data:image/png;base64,AAA',
        'ftp://example.invalid/x.png',
        'https://github.com/o/r/raw/main/x.png',
        'http://github.com/o/r/raw/main/x.png',
        'https://github.com:443/o/r/raw/main/x.png',
        'https://user@github.com/o/r/raw/main/x.png',
        'https://github.com/o/r/blob/main/x.png?raw=true',
        'https://github.com/user-attachments/files/1/x.png',
        'https://github.com/user-attachments/assets',
        'https://github.com/user-attachments/assets/',
        'https://github.com/user-attachments/assets/?v=1',
        'https://github.com/user-attachments/assets/#frag',
        'https://github.com/USER-ATTACHMENTS/assets/abc',
        'https://gist.github.com/o/1',
        'https://gist.github.com:443/o/1',
        'https://',
        'https:///path',
        'https://user@/x.png',
        'https://:443/x.png',
        'https://github.com',
        'https://[]/x.png',
        'https://[::1]junk/x.png',
        r'https://github.com\x.png',
      ];
      for (final String destination in nonFillDestinations) {
        expect(
          isMarkdownFillFormDestination(destination),
          isFalse,
          reason: 'expected non-fill form for $destination',
        );
      }
    });
  });

  group('resolveMarkdownImageAttributes', () {
    test(
      'scales bare-integer pairs proportionally to 2000 and keeps bare status',
      () {
        // Mutations that must fail this test:
        // - skipping the 2000 clamp;
        // - clamping each side independently instead of scaling bare pairs
        //   proportionally;
        // - removing the floor at 1 on scaled sides (5000 x 1 and 1 x 5000
        //   round to 0);
        // - rejecting leading-zero bare digits such as 0300.
        const List<(String, String, double, double)> pairs =
            <(String, String, double, double)>[
              ('2400', '1600', 2000.0, 1333.0),
              ('100', '3000', 67.0, 2000.0),
              ('1000', '3000', 667.0, 2000.0),
              ('2001', '10', 2000.0, 10.0),
              ('5000', '1', 2000.0, 1.0),
              ('1', '5000', 1.0, 2000.0),
              ('4000', '3', 2000.0, 2.0),
              ('0300', '200', 300.0, 200.0),
              ('2000', '2000', 2000.0, 2000.0),
            ];

        for (final (String w, String h, double expW, double expH) in pairs) {
          final MarkdownImageAttributes relative =
              resolveMarkdownImageAttributes(
                ImageNode(
                  destination: 'img/x.png',
                  alt: '',
                  widthText: w,
                  heightText: h,
                ),
              );
          expect(
            relative,
            MarkdownImageAttributes(
              pixelWidth: expW,
              maxHeight: expH,
              bothBarePixelSizes: true,
              usesFillForm: false,
            ),
            reason: 'relative $w x $h',
          );

          final MarkdownImageAttributes external =
              resolveMarkdownImageAttributes(
                ImageNode(
                  destination: 'https://example.invalid/x.png',
                  alt: '',
                  widthText: w,
                  heightText: h,
                ),
              );
          expect(
            external,
            MarkdownImageAttributes(
              pixelWidth: expW,
              maxHeight: expH,
              bothBarePixelSizes: true,
              usesFillForm: true,
            ),
            reason: 'external $w x $h',
          );
        }
      },
    );

    test('applies independent clamp before bare-digit test for unit, decimal, and padded sides', () {
      // Mutations that must fail this test:
      // - testing bare-digit strings before the clamp (300 x 2600px gives
      //   bothBarePixelSizes: false);
      // - keeping postClampBareW = isBareW in the over-2000 branch (2600px x
      //   300 and 2600px x 2600px give bothBarePixelSizes: false);
      // - scaling unit sides proportionally (2400px x 1600px gives height
      //   1333 instead of 1600);
      // - counting 300px x 200px as bare integers (bothBarePixelSizes: true);
      // - trimming before the bare-digit check ('300 ' x '200' gives
      //   bothBarePixelSizes: true);
      // - rejecting leading '+' in _leadingNumberPattern (+300 and +2600 give
      //   pixelWidth: null) or omitting leading '+' in _percentDimensionPattern
      //   (+50% gives pixelWidth: 50.0).
      const String fillUrl = 'https://example.invalid/x.png';

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '2400px',
            heightText: '1600px',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 1600.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '300px',
            heightText: '200px',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 300.0,
          maxHeight: 200.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      // Over-2000 side with units clamps to bare '2000' first, so both sides
      // are bare pixel sizes after the clamp.
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '300',
            heightText: '2600px',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 300.0,
          maxHeight: 2000.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '2600px',
            heightText: '300',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 300.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '2600px',
            heightText: '2600px',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 2000.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '300.5',
            heightText: '200',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 300.5,
          maxHeight: 200.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '300 ',
            heightText: '200',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 300.0,
          maxHeight: 200.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '+300',
            heightText: '200',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 300.0,
          maxHeight: 200.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(destination: fillUrl, alt: '', widthText: '+2600'),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(destination: fillUrl, alt: '', widthText: '+50%'),
        ),
        const MarkdownImageAttributes(
          widthFraction: null,
          pixelWidth: null,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(destination: fillUrl, alt: '', widthText: '2400'),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(destination: fillUrl, alt: '', heightText: '2400'),
        ),
        const MarkdownImageAttributes(
          pixelWidth: null,
          maxHeight: 2000.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );
    });

    test('handles percentages, ignores percentage height, and falls back to int width/height', () {
      // Mutations that must fail this test:
      // - reading a percentage height as a pixel maximum height;
      // - ignoring node.width / node.height when widthText / heightText is
      //   null;
      // - setting usesFillForm on github.com raw URLs or uppercase asset
      //   paths.
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '50%',
            heightText: '60',
          ),
        ),
        const MarkdownImageAttributes(
          widthFraction: 0.5,
          pixelWidth: null,
          maxHeight: 60.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '50%',
            heightText: '50%',
          ),
        ),
        const MarkdownImageAttributes(
          widthFraction: 0.5,
          pixelWidth: null,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '300',
            heightText: '200%',
          ),
        ),
        const MarkdownImageAttributes(
          widthFraction: null,
          pixelWidth: 300.0,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      final MarkdownImageAttributes handBuilt = resolveMarkdownImageAttributes(
        const ImageNode(
          destination: 'https://example.invalid/x.png',
          alt: '',
          width: 2400,
          height: 1600,
        ),
      );
      expect(
        handBuilt,
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 1333.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );
      expect(
        handBuilt.hashCode,
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 1333.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ).hashCode,
      );

      // Host-rule combination with two bare integer sizes.
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://github.com/o/r/raw/main/x.png',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
        ).usesFillForm,
        isFalse,
      );
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://raw.githubusercontent.com/o/r/main/x.png',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
        ).usesFillForm,
        isTrue,
      );
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://GitHub.com/x.png',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
        ).usesFillForm,
        isTrue,
      );
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://github.com/USER-ATTACHMENTS/assets/abc',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
        ).usesFillForm,
        isFalse,
      );
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://github.com/user-attachments/assets',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
        ).usesFillForm,
        isFalse,
      );
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(
            destination: 'https://github.com/user-attachments/assets/abc',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
        ).usesFillForm,
        isTrue,
      );
    });

    test(
      'prefers widthText and heightText over parsed integer width and height',
      () {
        // Mutation that must fail this test: swapping `widthText ??` for
        // `width ??` (parsed 300px x 200px has int width=300, height=200 and
        // would become bothBarePixelSizes: true; hand-built node would resolve
        // to 5 x 5).
        final MarkdownDocument doc = const MarkdownEngine().parse(
          'Text <img src="https://example.invalid/x.png" width="300px" height="200px">',
          options: const MarkdownOptions.github(),
        );
        final ParagraphNode paragraph = doc.blocks.single as ParagraphNode;
        final ImageNode parsed = paragraph.children
            .whereType<ImageNode>()
            .single;
        expect(parsed.widthText, '300px');
        expect(parsed.heightText, '200px');
        expect(parsed.width, 300);
        expect(parsed.height, 200);
        expect(
          resolveMarkdownImageAttributes(parsed),
          const MarkdownImageAttributes(
            pixelWidth: 300.0,
            maxHeight: 200.0,
            bothBarePixelSizes: false,
            usesFillForm: false,
          ),
        );

        expect(
          resolveMarkdownImageAttributes(
            const ImageNode(
              destination: 'https://example.invalid/x.png',
              alt: '',
              widthText: '300px',
              heightText: '200px',
              width: 5,
              height: 5,
            ),
          ),
          const MarkdownImageAttributes(
            pixelWidth: 300.0,
            maxHeight: 200.0,
            bothBarePixelSizes: false,
            usesFillForm: false,
          ),
        );
      },
    );

    test('drops zero and negative dimensions', () {
      // Mutation that must fail this test: changing `<= 0` to `< 0` in
      // _parseLeadingPositiveNumber or relaxing positive-value checks on
      // rawW / rawH.
      const String fillUrl = 'https://example.invalid/x.png';
      for (final String badWidth in const <String>['0', '0px', '-300']) {
        expect(
          resolveMarkdownImageAttributes(
            ImageNode(
              destination: fillUrl,
              alt: '',
              widthText: badWidth,
              heightText: '200',
            ),
          ),
          const MarkdownImageAttributes(
            pixelWidth: null,
            maxHeight: 200.0,
            bothBarePixelSizes: false,
            usesFillForm: false,
          ),
          reason: 'widthText=$badWidth',
        );
      }

      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(destination: fillUrl, alt: '', width: 0, height: 200),
        ),
        const MarkdownImageAttributes(
          pixelWidth: null,
          maxHeight: 200.0,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );
      expect(
        resolveMarkdownImageAttributes(
          const ImageNode(destination: fillUrl, alt: '', width: 200, height: 0),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 200.0,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );
    });

    test('clamps overflowing digit runs to 2000 without NaN or dropping', () {
      // Mutation that must fail this test: restoring `!value.isFinite`
      // rejection in _parseLeadingPositiveNumber (drops overflowing sides to
      // null).
      const String fillUrl = 'https://example.invalid/x.png';
      final String huge = '1' * 400;

      expect(
        resolveMarkdownImageAttributes(
          ImageNode(destination: fillUrl, alt: '', widthText: huge),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: null,
          bothBarePixelSizes: false,
          usesFillForm: false,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: huge,
            heightText: '200',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 1.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '200',
            heightText: huge,
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 1.0,
          maxHeight: 2000.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: huge,
            heightText: huge,
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 2000.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );

      expect(
        resolveMarkdownImageAttributes(
          ImageNode(
            destination: fillUrl,
            alt: '',
            widthText: '2${'0' * 400}',
            heightText: '1${'0' * 400}',
          ),
        ),
        const MarkdownImageAttributes(
          pixelWidth: 2000.0,
          maxHeight: 1000.0,
          bothBarePixelSizes: true,
          usesFillForm: true,
        ),
      );
    });
  });

  group('GitHub file-view image box and fill painting', () {
    const Color sentinelFill = Color(0xFF1A2B3C);
    const MarkdownThemeData themedFill = MarkdownThemeData.light(
      imageBackground: sentinelFill,
    );

    testWidgets(
      'engine Image widgets pass markdownImageFit and leave width and height null',
      (WidgetTester tester) async {
        // Mutation that must fail this test: leaving pixel width/height on
        // Image.memory or Image.network, or hard-coding a fit other than
        // markdownImageFit(node).
        final String dataUri = _makePngDataUri(20, 10);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400.0,
                child: MarkdownView(
                  '<p><img src="$dataUri" width="80" height="40" alt="a"></p>\n\n'
                  '<p><img src="https://example.invalid/x.png" width="80" height="40" alt="b"></p>\n',
                  scrollable: false,
                  selectable: false,
                  options: const MarkdownOptions(
                    resolveHtml: true,
                    urlPolicy: MarkdownUrlPolicy.strict(
                      allowSafeImageDataUrls: true,
                    ),
                  ),
                  delegates: const MarkdownBuilderDelegates(
                    imagePolicy: MarkdownImagePolicy.load,
                  ),
                ),
              ),
            ),
          ),
        );

        final List<Image> mounted = tester
            .widgetList<Image>(find.byType(Image))
            .toList();
        expect(mounted, hasLength(2));
        for (final Image img in mounted) {
          expect(img.width, isNull);
          expect(img.height, isNull);
          expect(
            img.fit,
            markdownImageFit(const ImageNode(destination: 'x.png', alt: '')),
          );
        }
      },
    );

    testWidgets(
      'relative vs fill-form width="2400" height="1600" in 300 px before and after decode',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // - keeping the attribute ratio after decode on a relative image
        //   (stays 300 x 199.95 instead of 300 x 300);
        // - using the natural ratio after decode on a fill-form image (becomes
        //   300 x 300 instead of 300 x 199.95);
        // - painting the image fill on relative images or omitting it on
        //   fill-form images.
        final Uint8List square2400 = _makePngBytes(2400, 2400);
        final Uint8List tall400x800 = _makePngBytes(400, 800);
        final double radius = themedFill.chromeMetrics.cardBorderRadius;

        // Relative destination: 300 x 199.95 before decode, 300 x 300 after,
        // with no image fill.
        const ImageNode relativeNode = ImageNode(
          destination: 'img/x.png',
          alt: '',
          widthText: '2400',
          heightText: '1600',
        );
        final relativeControlled = await _pumpControlledBox(
          tester,
          node: relativeNode,
          bytes: square2400,
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          relativeControlled.box,
          const Size(300.0, 199.95),
          300.0,
          reason: 'relative pre-decode',
        );
        expect(
          relativeControlled.box,
          isNot(paints..rrect(color: sentinelFill)),
        );

        await relativeControlled.completeDecode();
        _expectSizeAndDryLayout(
          relativeControlled.box,
          const Size(300.0, 300.0),
          300.0,
          reason: 'relative post-decode',
        );
        expect(
          relativeControlled.box,
          isNot(paints..rrect(color: sentinelFill)),
        );

        // Fill-form destination: 300 x 199.95 before and after decode, with
        // rounded effectiveImageBackground fill and clip.
        const ImageNode fillNode = ImageNode(
          destination: 'https://example.invalid/x.png',
          alt: '',
          widthText: '2400',
          heightText: '1600',
        );
        final fillControlled = await _pumpControlledBox(
          tester,
          node: fillNode,
          bytes: square2400,
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          fillControlled.box,
          const Size(300.0, 199.95),
          300.0,
          reason: 'fill-form pre-decode',
        );
        final RRect expectedRRect = RRect.fromRectAndRadius(
          Offset.zero & fillControlled.box.size,
          Radius.circular(radius),
        );
        expect(
          fillControlled.box,
          paints
            ..rrect(rrect: expectedRRect, color: sentinelFill)
            ..clipRRect(rrect: expectedRRect),
        );

        await fillControlled.completeDecode();
        _expectSizeAndDryLayout(
          fillControlled.box,
          const Size(300.0, 199.95),
          300.0,
          reason: 'fill-form post-decode 2400x2400',
        );
        expect(
          fillControlled.box,
          paints
            ..rrect(rrect: expectedRRect, color: sentinelFill)
            ..clipRRect(rrect: expectedRRect),
        );

        // Tall 400x800 under fill-form URL stays 300 x 199.95 with the picture
        // contained inside it on the fill.
        final RenderPercentSizedImage fillTallBox = await _pumpSizedBox(
          tester,
          node: fillNode,
          bytes: tall400x800,
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          fillTallBox,
          const Size(300.0, 199.95),
          300.0,
          reason: 'fill-form post-decode 400x800',
        );
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
        expect(fillTallBox, paints..rrect(color: sentinelFill));
      },
    );

    testWidgets(
      'height alone acts as a maximum height and shrinks width proportionally when it binds',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // - treating height as a fixed height (20x10 at height="100" becomes
        //   100 px tall);
        // - failing to shrink width when height alone binds (400x800 at
        //   height="100" in 300 px becomes 300 x 100 instead of 50 x 100);
        // - painting the image fill when only height is set on an external URL.
        final Uint8List small20x10 = _makePngBytes(20, 10);
        final Uint8List tall400x800 = _makePngBytes(400, 800);

        final RenderPercentSizedImage smallBox = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'img/x.png',
            alt: '',
            heightText: '100',
          ),
          bytes: small20x10,
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(smallBox, const Size(20.0, 10.0), 300.0);
        expect(smallBox.getMaxIntrinsicWidth(double.infinity), 20.0);
        expect(smallBox, isNot(paints..rrect(color: sentinelFill)));

        for (final String dest in const <String>[
          'img/x.png',
          'https://example.invalid/x.png',
        ]) {
          final RenderPercentSizedImage tallBox = await _pumpSizedBox(
            tester,
            node: ImageNode(destination: dest, alt: '', heightText: '100'),
            bytes: tall400x800,
            maxWidth: 300.0,
            theme: themedFill,
          );
          _expectSizeAndDryLayout(
            tallBox,
            const Size(50.0, 100.0),
            300.0,
            reason: dest,
          );
          expect(
            tallBox.getMaxIntrinsicWidth(double.infinity),
            closeTo(50.0, 1e-6),
            reason: dest,
          );
          expect(
            tallBox,
            isNot(paints..rrect(color: sentinelFill)),
            reason: dest,
          );
        }
      },
    );

    testWidgets(
      'host rule, unit sides, clamped unit sides, percentages, and contained boxes',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // - deciding fill by http(s) scheme alone (github.com/o/r/raw gets fill
        //   and 300 x 400 instead of 300 x 300);
        // - counting unit sides as bare integers (300px x 200px gets fill);
        // - failing to clamp over-2000 unit sides to bare 2000 before the bare
        //   test (300 x 2600px loses fill and 300 x 2000);
        // - treating percentage height as a pixel cap (50% x 50% capped to 50).
        final Uint8List square240 = _makePngBytes(240, 240);
        final Uint8List square20 = _makePngBytes(20, 20);
        final Uint8List wide40x10 = _makePngBytes(40, 10);
        final Uint8List tall2400x4800 = _makePngBytes(2400, 4800);

        // github.com raw -> non-fill, natural ratio 300 x 300.
        final RenderPercentSizedImage ghRaw = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'https://github.com/o/r/raw/main/x.png',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
          bytes: square240,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(ghRaw, const Size(300.0, 300.0), 400.0);
        expect(ghRaw, isNot(paints..rrect(color: sentinelFill)));

        // raw.githubusercontent.com -> fill form, attribute ratio 300 x 400.
        final RenderPercentSizedImage rawGh = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'https://raw.githubusercontent.com/o/r/main/x.png',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
          bytes: square240,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(rawGh, const Size(300.0, 400.0), 400.0);
        expect(rawGh, paints..rrect(color: sentinelFill));

        // 300px x 200px on 240x240 -> 300 x 200, no fill in either form.
        for (final String dest in const <String>[
          'img/x.png',
          'https://example.invalid/x.png',
        ]) {
          final RenderPercentSizedImage unitBox = await _pumpSizedBox(
            tester,
            node: ImageNode(
              destination: dest,
              alt: '',
              widthText: '300px',
              heightText: '200px',
            ),
            bytes: square240,
            maxWidth: 400.0,
            theme: themedFill,
          );
          _expectSizeAndDryLayout(
            unitBox,
            const Size(300.0, 200.0),
            400.0,
            reason: dest,
          );
          expect(
            unitBox,
            isNot(paints..rrect(color: sentinelFill)),
            reason: dest,
          );
        }

        // 300 x 2600px under fill form -> clamped to bare 300 x 2000 on fill.
        final RenderPercentSizedImage clampedUnitFill = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '300',
            heightText: '2600px',
          ),
          bytes: square240,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          clampedUnitFill,
          const Size(300.0, 2000.0),
          400.0,
        );
        expect(clampedUnitFill, paints..rrect(color: sentinelFill));

        // 50% x 50% on 240x240 in 400 px -> 200 x 200, no fill.
        final RenderPercentSizedImage pctBoth = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '50%',
            heightText: '50%',
          ),
          bytes: square240,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(pctBoth, const Size(200.0, 200.0), 400.0);
        expect(pctBoth, isNot(paints..rrect(color: sentinelFill)));

        // width="300" height="100" on 20x20 in 400 px -> 300 x 100 contained.
        final RenderPercentSizedImage cappedSquare = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'img/x.png',
            alt: '',
            widthText: '300',
            heightText: '100',
          ),
          bytes: square20,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(cappedSquare, const Size(300.0, 100.0), 400.0);
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);

        // width="50%" height="60" in 400 px: 200 x 60 on 20x20, 200 x 50 on
        // 40x10.
        const ImageNode pctHeightNode = ImageNode(
          destination: 'img/x.png',
          alt: '',
          widthText: '50%',
          heightText: '60',
        );
        final RenderPercentSizedImage pctSquare = await _pumpSizedBox(
          tester,
          node: pctHeightNode,
          bytes: square20,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(pctSquare, const Size(200.0, 60.0), 400.0);

        final RenderPercentSizedImage pctWide = await _pumpSizedBox(
          tester,
          node: pctHeightNode,
          bytes: wide40x10,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(pctWide, const Size(200.0, 50.0), 400.0);

        // width="80" height="40" before decode -> 80 x 40, maxIntrinsicWidth 80.
        final preDecode80x40 = await _pumpControlledBox(
          tester,
          node: const ImageNode(
            destination: 'img/x.png',
            alt: '',
            widthText: '80',
            heightText: '40',
          ),
          bytes: square20,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          preDecode80x40.box,
          const Size(80.0, 40.0),
          400.0,
        );
        expect(preDecode80x40.box.getMaxIntrinsicWidth(double.infinity), 80.0);

        // width="80" alone -> maxIntrinsicWidth 80.
        final RenderPercentSizedImage width80Only = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'img/x.png',
            alt: '',
            widthText: '80',
          ),
          bytes: square240,
          maxWidth: 400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(width80Only, const Size(80.0, 80.0), 400.0);
        expect(width80Only.getMaxIntrinsicWidth(double.infinity), 80.0);

        // width="2400px" height="1600px" -> width 2000, maxHeight 1600, no fill.
        final RenderPercentSizedImage unitClamped = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '2400px',
            heightText: '1600px',
          ),
          bytes: tall2400x4800,
          maxWidth: 2400.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          unitClamped,
          const Size(2000.0, 1600.0),
          2400.0,
        );
        expect(unitClamped.getMaxIntrinsicWidth(double.infinity), 2000.0);
        expect(unitClamped, isNot(paints..rrect(color: sentinelFill)));

        // sizeMarkdownImage without theme paints no fill even on fill-form URL.
        final RenderPercentSizedImage noThemeFill = await _pumpSizedBox(
          tester,
          node: const ImageNode(
            destination: 'https://example.invalid/x.png',
            alt: '',
            widthText: '300',
            heightText: '400',
          ),
          bytes: square240,
          maxWidth: 400.0,
        );
        _expectSizeAndDryLayout(noThemeFill, const Size(300.0, 400.0), 400.0);
        expect(noThemeFill, isNot(paints..rrect(color: sentinelFill)));
        expect(
          noThemeFill,
          isNot(paints..rrect(color: themedFill.codeBackground)),
        );
      },
    );

    testWidgets(
      'non-RenderImage builder children resolve natural size via dry layout',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // - returning null from _naturalSize when renderImage == null (keeps
        //   300 x 199.95 on SizedBox(20, 20) and AspectRatio(4), keeps
        //   300 x 100 and maxIntrinsicWidth 400 on height-only
        //   SizedBox(400, 800), and keeps 300 x 100 on height-only
        //   AspectRatio(0.5));
        // - using the natural ratio instead of the attribute ratio on a
        //   fill-form URL (square builder child becomes 300 x 300 instead of
        //   300 x 199.95).
        const ImageNode relativeBoth = ImageNode(
          destination: 'img/x.png',
          alt: '',
          widthText: '2400',
          heightText: '1600',
        );
        const ImageNode relativeHeightOnly = ImageNode(
          destination: 'img/x.png',
          alt: '',
          heightText: '100',
        );
        const ImageNode fillBoth = ImageNode(
          destination: 'https://example.invalid/x.png',
          alt: '',
          widthText: '2400',
          heightText: '1600',
        );

        // width="2400" height="1600" on square SizedBox -> 300 x 300.
        final RenderPercentSizedImage squareSizedBox = await _pumpBuilderBox(
          tester,
          node: relativeBoth,
          child: const SizedBox(width: 20.0, height: 20.0),
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          squareSizedBox,
          const Size(300.0, 300.0),
          300.0,
          reason: 'square SizedBox',
        );
        expect(squareSizedBox.child!.size, const Size(300.0, 300.0));
        expect(squareSizedBox, isNot(paints..rrect(color: sentinelFill)));

        // width="2400" height="1600" on AspectRatio(4) -> 300 x 75.
        final RenderPercentSizedImage wideAspect = await _pumpBuilderBox(
          tester,
          node: relativeBoth,
          child: const AspectRatio(aspectRatio: 4.0, child: SizedBox.expand()),
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          wideAspect,
          const Size(300.0, 75.0),
          300.0,
          reason: 'AspectRatio(4)',
        );
        expect(wideAspect.child!.size, const Size(300.0, 75.0));
        expect(wideAspect, isNot(paints..rrect(color: sentinelFill)));

        // height="100" on SizedBox(400, 800) -> 50 x 100, maxIntrinsic 50,
        // minIntrinsic 0.
        final RenderPercentSizedImage tallSizedBox = await _pumpBuilderBox(
          tester,
          node: relativeHeightOnly,
          child: const SizedBox(width: 400.0, height: 800.0),
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          tallSizedBox,
          const Size(50.0, 100.0),
          300.0,
          reason: 'tall SizedBox height-only',
        );
        expect(tallSizedBox.child!.size, const Size(50.0, 100.0));
        expect(
          tallSizedBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(50.0, 1e-6),
        );
        expect(tallSizedBox.getMinIntrinsicWidth(double.infinity), 0.0);

        // height="100" on AspectRatio(0.5) -> 50 x 100.
        final RenderPercentSizedImage tallAspect = await _pumpBuilderBox(
          tester,
          node: relativeHeightOnly,
          child: const AspectRatio(aspectRatio: 0.5, child: SizedBox.expand()),
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          tallAspect,
          const Size(50.0, 100.0),
          300.0,
          reason: 'AspectRatio(0.5) height-only',
        );
        expect(tallAspect.child!.size, const Size(50.0, 100.0));

        // Fill-form URL with width="2400" height="1600" on square SizedBox
        // keeps 300 x 199.95 on fill.
        final RenderPercentSizedImage fillSquare = await _pumpBuilderBox(
          tester,
          node: fillBoth,
          child: const SizedBox(width: 20.0, height: 20.0),
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          fillSquare,
          const Size(300.0, 199.95),
          300.0,
          reason: 'fill-form square SizedBox',
        );
        expect(fillSquare, paints..rrect(color: sentinelFill));

        // Zero-height builder child stays on the pre-decode path (300 x 199.95).
        final RenderPercentSizedImage emptyBuilder = await _pumpBuilderBox(
          tester,
          node: relativeBoth,
          child: const SizedBox.shrink(),
          maxWidth: 300.0,
          theme: themedFill,
        );
        _expectSizeAndDryLayout(
          emptyBuilder,
          const Size(300.0, 199.95),
          300.0,
          reason: 'zero-height pre-decode builder child',
        );
      },
    );

    testWidgets(
      'width-only empty-alt placeholder intrinsic heights agree with layout and dry layout when narrower than pixel width',
      (WidgetTester tester) async {
        // Mutation that must fail this test: restoring isPlaceholder early
        // returns in computeMinIntrinsicHeight / computeMaxIntrinsicHeight so
        // they query child intrinsic height at _pixelWidth (2000) instead of
        // resolving through _resolveLayout at BoxConstraints(maxWidth: width).
        const ImageNode node = ImageNode(
          destination: 'https://example.invalid/x.png',
          alt: '',
          widthText: '2000',
        );
        const String longPlaceholderText =
            'Image unavailable placeholder text that wraps into several lines '
            'when constrained below two thousand pixels';

        final Map<double, double> heightsByWidth = <double, double>{};
        for (final double w in const <double>[100.0, 500.0]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      key: UniqueKey(),
                      constraints: BoxConstraints(maxWidth: w),
                      child: sizeMarkdownImage(
                        node,
                        const MarkdownImagePlaceholderBox(
                          child: Text(
                            longPlaceholderText,
                            style: TextStyle(fontSize: 14.0),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull, reason: 'w=$w');
          final RenderPercentSizedImage box = tester
              .renderObject<RenderPercentSizedImage>(
                find.byType(MarkdownPercentSizedImage),
              );
          final Size dry = box.getDryLayout(BoxConstraints(maxWidth: w));
          final double minIntrinsicH = box.getMinIntrinsicHeight(w);
          final double maxIntrinsicH = box.getMaxIntrinsicHeight(w);

          expect(box.size.width, closeTo(w, 1e-6), reason: 'w=$w');
          expect(dry.width, closeTo(w, 1e-6), reason: 'w=$w');
          expect(dry.height, closeTo(box.size.height, 1e-6), reason: 'w=$w');
          expect(
            minIntrinsicH,
            closeTo(box.size.height, 1e-6),
            reason: 'minIntrinsicHeight at w=$w',
          );
          expect(
            maxIntrinsicH,
            closeTo(box.size.height, 1e-6),
            reason: 'maxIntrinsicHeight at w=$w',
          );
          expect(
            box.getMinIntrinsicWidth(double.infinity),
            2000.0,
            reason: 'w=$w',
          );
          expect(
            box.getMaxIntrinsicWidth(double.infinity),
            2000.0,
            reason: 'w=$w',
          );
          heightsByWidth[w] = box.size.height;
        }
        expect(heightsByWidth[100.0]!, greaterThan(heightsByWidth[500.0]!));
      },
    );

    testWidgets(
      'zero cardBorderRadius paints effectiveImageBackground as a rect without a rounded clip',
      (WidgetTester tester) async {
        // Mutation that must fail this test: skipping the drawRect fill in
        // RenderPercentSizedImage.paint when cardBorderRadius is 0.0, or
        // pushing a rounded clip at radius 0.0.
        const MarkdownThemeData zeroRadiusTheme = MarkdownThemeData.light(
          imageBackground: sentinelFill,
          chromeMetrics: MarkdownChromeMetrics(cardBorderRadius: 0.0),
        );
        const ImageNode fillNode = ImageNode(
          destination: 'https://example.invalid/x.png',
          alt: '',
          widthText: '300',
          heightText: '200',
        );
        final RenderPercentSizedImage box = await _pumpBuilderBox(
          tester,
          node: fillNode,
          child: const SizedBox(width: 20.0, height: 20.0),
          maxWidth: 400.0,
          theme: zeroRadiusTheme,
        );
        _expectSizeAndDryLayout(box, const Size(300.0, 200.0), 400.0);
        expect(
          box,
          paints..rect(rect: Offset.zero & box.size, color: sentinelFill),
        );
        expect(box, isNot(paints..rrect()));
        expect(box, isNot(paints..clipRRect()));
      },
    );

    testWidgets(
      'in-place updateRenderObject applies changes to usesFillForm, hasEmptyAlt, and theme',
      (WidgetTester tester) async {
        // Mutations that must fail this test: dropping usesFillForm,
        // hasEmptyAlt, or theme from
        // MarkdownPercentSizedImage.updateRenderObject.
        const Color fillA = Color(0xFF112233);
        const Color fillB = Color(0xFF445566);
        const MarkdownThemeData themeA = MarkdownThemeData.light(
          imageBackground: fillA,
        );
        const MarkdownThemeData themeB = MarkdownThemeData.light(
          imageBackground: fillB,
        );

        Future<RenderPercentSizedImage> pumpConfig({
          required bool usesFillForm,
          required bool hasEmptyAlt,
          required MarkdownThemeData? theme,
          required Widget child,
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SingleChildScrollView(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 300.0),
                        child: MarkdownPercentSizedImage(
                          fraction: null,
                          pixelWidth: 2000.0,
                          maxHeight: 1333.0,
                          usesFillForm: usesFillForm,
                          hasEmptyAlt: hasEmptyAlt,
                          theme: theme,
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          return tester.renderObject<RenderPercentSizedImage>(
            find.byType(MarkdownPercentSizedImage),
          );
        }

        // Initial non-fill square child: natural ratio 300 x 300, no fill.
        final RenderPercentSizedImage box = await pumpConfig(
          usesFillForm: false,
          hasEmptyAlt: false,
          theme: themeA,
          child: const SizedBox(width: 20.0, height: 20.0),
        );
        expect(box.size.width, closeTo(300.0, 1e-2));
        expect(box.size.height, closeTo(300.0, 1e-2));
        expect(box, isNot(paints..rrect(color: fillA)));

        // Enable usesFillForm in place: attribute ratio 300 x 199.95 on fillA.
        final RenderPercentSizedImage afterFill = await pumpConfig(
          usesFillForm: true,
          hasEmptyAlt: false,
          theme: themeA,
          child: const SizedBox(width: 20.0, height: 20.0),
        );
        expect(identical(afterFill, box), isTrue);
        expect(box.size.width, closeTo(300.0, 1e-2));
        expect(box.size.height, closeTo(199.95, 1e-2));
        expect(box, paints..rrect(color: fillA));

        // Update theme in place: fill color switches from fillA to fillB.
        final RenderPercentSizedImage afterTheme = await pumpConfig(
          usesFillForm: true,
          hasEmptyAlt: false,
          theme: themeB,
          child: const SizedBox(width: 20.0, height: 20.0),
        );
        expect(identical(afterTheme, box), isTrue);
        expect(box, paints..rrect(color: fillB));
        expect(box, isNot(paints..rrect(color: fillA)));

        // Mount placeholder with hasEmptyAlt: false -> compressible 40 x 20.
        const Widget placeholderChild = MarkdownImagePlaceholderBox(
          child: SizedBox(width: 40.0, height: 20.0),
        );
        final RenderPercentSizedImage withNonEmptyAlt = await pumpConfig(
          usesFillForm: true,
          hasEmptyAlt: false,
          theme: themeB,
          child: placeholderChild,
        );
        expect(identical(withNonEmptyAlt, box), isTrue);
        expect(box.size, const Size(40.0, 20.0));
        expect(box.getMinIntrinsicWidth(double.infinity), 0.0);

        // Enable hasEmptyAlt in place on the same placeholder -> attribute box
        // 300 x 1333 with minIntrinsicWidth 2000.
        final RenderPercentSizedImage withEmptyAlt = await pumpConfig(
          usesFillForm: true,
          hasEmptyAlt: true,
          theme: themeB,
          child: placeholderChild,
        );
        expect(identical(withEmptyAlt, box), isTrue);
        expect(box.getMinIntrinsicWidth(double.infinity), 2000.0);
        expect(box.size.width, closeTo(300.0, 1e-2));
        expect(box.size.height, closeTo(1333.0, 1e-2));
        expect(box, paints..rrect(color: fillB));
      },
    );

    testWidgets(
      'detaching MarkdownImagePlaceholderBox under a live RenderPercentSizedImage triggers relayout to the image box',
      (WidgetTester tester) async {
        // Mutation that must fail this test: removing box.markNeedsLayout()
        // from RenderMarkdownImagePlaceholder.detach (RepaintBoundary holds a
        // tight relayout boundary from the empty-alt placeholder box, so
        // without detach notifying RenderPercentSizedImage the box stays stuck
        // at 300 x 1333 instead of relaying out to 300 x 300).
        _clearImageCache();
        addTearDown(_clearImageCache);
        final Uint8List square20 = _makePngBytes(20, 20);
        const ImageNode node = ImageNode(
          destination: 'img/x.png',
          alt: '',
          widthText: '2400',
          heightText: '1600',
        );

        Future<RenderPercentSizedImage> pumpWithInnerChild(Widget inner) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SingleChildScrollView(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 300.0),
                        child: sizeMarkdownImage(
                          node,
                          RepaintBoundary(child: inner),
                          theme: themedFill,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          return tester.renderObject<RenderPercentSizedImage>(
            find.byType(MarkdownPercentSizedImage),
          );
        }

        final RenderPercentSizedImage box = await pumpWithInnerChild(
          const MarkdownImagePlaceholderBox(
            child: SizedBox(width: 40.0, height: 20.0),
          ),
        );
        expect(box.size.width, closeTo(300.0, 1e-2));
        expect(box.size.height, closeTo(1333.0, 1e-2));
        expect(box.getMinIntrinsicWidth(double.infinity), 2000.0);

        final RenderPercentSizedImage afterSwap = await pumpWithInnerChild(
          Image.memory(
            Uint8List.fromList(square20),
            fit: markdownImageFit(node),
          ),
        );
        await _decodeAllImages(tester);
        expect(identical(afterSwap, box), isTrue);
        expect(box.size.width, closeTo(300.0, 1e-2));
        expect(box.size.height, closeTo(300.0, 1e-2));
        expect(box.getMinIntrinsicWidth(double.infinity), 0.0);
      },
    );
  });
}
