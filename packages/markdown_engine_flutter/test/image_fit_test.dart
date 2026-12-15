import 'package:flutter/widgets.dart' show BoxFit;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart' show ParagraphNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/image_sizing.dart'
    show
        MarkdownImageAttributes,
        isMarkdownFillFormDestination,
        resolveMarkdownImageAttributes;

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
}
