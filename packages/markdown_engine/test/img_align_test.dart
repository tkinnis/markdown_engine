// The `align` attribute of an `<img>`: the node keeps it as written, the
// export writes it back, and one reader interprets it.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/float_hosts.dart'
    show MarkdownFloatSide, floatSideOf;
import 'package:markdown_engine/src/html_block_parser.dart' show htmlImgAlignOf;
import 'package:test/test.dart';

import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// The eleven values HTML gives an image's `align` a meaning for.
const List<String> _keywords = <String>[
  'baseline',
  'bottom',
  'top',
  'texttop',
  'absbottom',
  'middle',
  'center',
  'absmiddle',
  'abscenter',
  'left',
  'right',
];

/// Values that are none of [_keywords] as written.
const List<String> _nonKeywords = <String>['foo', ' middle ', ''];

/// [keyword] with every other letter upper-cased, starting with the first.
String _mixedCase(String keyword) => <String>[
  for (int i = 0; i < keyword.length; i++)
    i.isEven ? keyword[i].toUpperCase() : keyword[i],
].join();

/// Each keyword in lower, upper and mixed case.
final List<String> _keywordSpellings = <String>[
  for (final String k in _keywords) ...<String>[
    k,
    k.toUpperCase(),
    _mixedCase(k),
  ],
];

/// Every value the parser and export tests write.
final List<String> _allValues = <String>[..._keywordSpellings, ..._nonKeywords];

final RegExp _imgTag = RegExp('<img\\b[^>]*>');
final RegExp _alignAttr = RegExp('\\salign="([^"]*)"');

/// The `align` values of the `<img>` elements in [html], in document order;
/// an `<img>` with no `align` contributes nothing.
List<String> _imgAligns(String html) => <String>[
  for (final RegExpMatch img in _imgTag.allMatches(html))
    ?_alignAttr.firstMatch(img.group(0)!)?.group(1),
];

/// The one image of the paragraph that is [document]'s only block.
ImageNode _paragraphImage(MarkdownDocument document) =>
    (document.blocks.single as ParagraphNode).children
        .whereType<ImageNode>()
        .single;

/// The one image of the HTML block that is [document]'s only block.
ImageNode _htmlBlockImage(MarkdownDocument document) =>
    ((document.blocks.single as HtmlBlockNode).resolvedBlocks.single
                as ParagraphNode)
            .children
            .single
        as ImageNode;

void main() {
  for (final (String label, MarkdownOptions options)
      in <(String, MarkdownOptions)>[
        ('github', const MarkdownOptions.github()),
        ('githubComment', const MarkdownOptions.githubComment()),
      ]) {
    group('$label: the node keeps align as written', () {
      // Mutations: lowercase or trim at parse; drop a value that is not a
      // keyword at parse; skip `align=""` in the export.
      test('in a paragraph, and the export writes it back', () {
        for (final String value in _allValues) {
          final MarkdownDocument document = _engine.parse(
            'x <img src="a.png" align="$value"> y\n',
            options: options,
          );
          expect(_paragraphImage(document).align, value, reason: value);
          expect(_imgAligns(document.toHtml()), <String>[value], reason: value);
        }
      });

      test('in an HTML block, and the export writes it back', () {
        for (final String value in _allValues) {
          final MarkdownDocument document = _engine.parse(
            '<img src="b.png" align="$value">\n',
            options: options,
          );
          expect(_htmlBlockImage(document).align, value, reason: value);
          expect(_imgAligns(document.toHtml()), <String>[value], reason: value);
        }
      });

      test('in a picture, from its fallback img', () {
        final MarkdownDocument plain = _engine.parse(
          '<picture><source srcset="c.png">'
          '<img src="c.png" align="right"></picture>\n',
          options: options,
        );
        final MarkdownInlineNode plainImage =
            (plain.blocks.single as ParagraphNode).children.single;
        expect(switch (plainImage) {
          ImageNode(:final String? align) => align,
          PictureInlineNode(:final String? align) => align,
          _ => fail('no image: $plainImage'),
        }, 'right');
        expect(_imgAligns(plain.toHtml()), <String>['right']);

        final MarkdownDocument themed = _engine.parse(
          'x <picture><source media="(prefers-color-scheme: dark)" '
          'srcset="d.png"><img src="c.png" align="Right"></picture> y\n',
          options: options,
        );
        final PictureInlineNode picture =
            (themed.blocks.single as ParagraphNode).children
                .whereType<PictureInlineNode>()
                .single;
        expect(picture.align, 'Right');
        expect(_imgAligns(themed.toHtml()), <String>['Right']);
      });

      // Mutation: skip `align=""` in the picture's export.
      test('in a themed picture, as written, and the export writes it back, '
          'align="" included', () {
        for (final String value in <String>['', 'foo', ' middle ']) {
          final MarkdownDocument document = _engine.parse(
            'x <picture><source media="(prefers-color-scheme: dark)" '
            'srcset="d.png"><img src="c.png" align="$value"></picture> y\n',
            options: options,
          );
          final PictureInlineNode picture =
              (document.blocks.single as ParagraphNode).children
                  .whereType<PictureInlineNode>()
                  .single;
          expect(picture.align, value, reason: value);
          expect(_imgAligns(document.toHtml()), <String>[value], reason: value);
        }
      });

      // Mutation: keep the control characters of the value as written.
      test('a control character in the value is written as U+FFFD', () {
        final MarkdownDocument inline = _engine.parse(
          'x <img src="a.png" align="le\u0001ft"> y\n',
          options: options,
        );
        expect(_paragraphImage(inline).align, 'le\uFFFDft');
        final MarkdownDocument block = _engine.parse(
          '<img src="a.png" align="le\u0001ft">\n',
          options: options,
        );
        expect(_htmlBlockImage(block).align, 'le\uFFFDft');
        expect(htmlImgAlignOf(_htmlBlockImage(block).align), isNull);
      });

      // Mutation: leave the inline switch in the paragraph's img reader.
      test('a paragraph and an HTML block give the same align, placement '
          'and float side', () {
        for (final String value in <String>[
          ..._keywords,
          for (final String k in _keywords) k.toUpperCase(),
        ]) {
          final ImageNode inline = _paragraphImage(
            _engine.parse(
              'Text <img align="$value" src="a.png">\n',
              options: options,
            ),
          );
          final ImageNode block = _htmlBlockImage(
            _engine.parse(
              '<img align="$value" src="a.png">\n',
              options: options,
            ),
          );
          expect(inline.align, value, reason: value);
          expect(block.align, inline.align, reason: value);
          expect(
            htmlImgAlignOf(block.align),
            htmlImgAlignOf(inline.align),
            reason: value,
          );
          expect(
            floatSideOf(block.align),
            floatSideOf(inline.align),
            reason: value,
          );
        }
      });
    });
  }

  group('the reader', () {
    // Mutations: a three-value reader; drop `absbottom`; trim; compare
    // with case; fold case beyond ASCII, which reads the dotless `ı`
    // (U+0131) as `I` and the long `ſ` (U+017F) as `S`.
    test('htmlImgAlignOf answers the eleven keywords in any ASCII case', () {
      for (final String k in _keywords) {
        for (final String spelling in <String>[
          k,
          k.toUpperCase(),
          _mixedCase(k),
        ]) {
          expect(htmlImgAlignOf(spelling), k, reason: spelling);
        }
      }
      for (final String? value in <String?>[
        ..._nonKeywords,
        null,
        ' left',
        'left ',
        'middle\t',
        'r\u0131ght',
        'm\u0131ddle',
        'ba\u017Feline',
        'ab\u017Fbottom',
      ]) {
        expect(htmlImgAlignOf(value), isNull, reason: '$value');
      }
    });

    // Mutations: a float side read from the exact string; fold case beyond
    // ASCII.
    test('floatSideOf answers left and right in any ASCII case', () {
      for (final String value in <String>['left', 'LEFT', 'Left', 'lEfT']) {
        expect(floatSideOf(value), MarkdownFloatSide.left, reason: value);
      }
      for (final String value in <String>['right', 'RIGHT', 'Right', 'rIgHt']) {
        expect(floatSideOf(value), MarkdownFloatSide.right, reason: value);
      }
      for (final String k in _keywords) {
        if (k == 'left' || k == 'right') {
          continue;
        }
        for (final String spelling in <String>[k, k.toUpperCase()]) {
          expect(floatSideOf(spelling), isNull, reason: spelling);
        }
      }
      for (final String? value in <String?>[
        ..._nonKeywords,
        null,
        ' left',
        'right ',
        'r\u0131ght',
        'R\u0131GHT',
      ]) {
        expect(floatSideOf(value), isNull, reason: '$value');
      }
    });
  });

  // Mutations: lowercase or trim at parse; skip `align=""` in the export;
  // drop a value that is not a keyword at parse.
  test('the export writes the align values of the img-align fixture', () {
    final String input = File(
      repoPath('corpus/github/inputs/img-align.md'),
    ).readAsStringSync();
    final String expected = File(
      repoPath('corpus/github/expected/img-align.html'),
    ).readAsStringSync();
    final List<String> recorded = _imgAligns(expected);
    expect(recorded, hasLength(34));
    expect(
      _imgAligns(
        _engine.parse(input, options: const MarkdownOptions.github()).toHtml(),
      ),
      recorded,
    );
  });

  // Mutation: read the paragraph's img with its own attribute loop, keeping
  // the last of a repeated attribute and dropping a `/` before `>`.
  test('a paragraph img reads its attributes as the tag reader reads them', () {
    for (final MarkdownOptions options in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.github(),
    ]) {
      final ImageNode written = _paragraphImage(
        _engine.parse(
          'x <img src="a b.png" alt=\'x\' width=10 height="20" title="t"> y\n',
          options: options,
        ),
      );
      expect(written.destination, 'a b.png');
      expect(written.alt, 'x');
      expect(written.title, 't');
      expect(written.width, 10);
      expect(written.height, 20);
      expect(written.widthText, options.resolveHtml ? '10' : null);
      expect(written.heightText, options.resolveHtml ? '20' : null);

      final ImageNode repeated = _paragraphImage(
        _engine.parse(
          'x <img src="a.png" src="b.png" alt="1" alt="2"> y\n',
          options: options,
        ),
      );
      expect(repeated.destination, 'a.png');
      expect(repeated.alt, '1');

      final ImageNode slash = _paragraphImage(
        _engine.parse('x <img src=a.png/> y\n', options: options),
      );
      expect(slash.destination, 'a.png/');
    }
  });

  group('without resolveHtml', () {
    // Mutation: fill align whatever resolveHtml says.
    test('neither site fills align', () {
      const MarkdownOptions options = MarkdownOptions();
      final ImageNode inline = _paragraphImage(
        _engine.parse('Text <img align="TOP" src="a.png">\n', options: options),
      );
      expect(inline.destination, 'a.png');
      expect(inline.align, isNull);
      final ImageNode block = _htmlBlockImage(
        _engine.parse('<img align="TOP" src="a.png">\n', options: options),
      );
      expect(block.align, isNull);
    });

    // Mutation: keep the paragraph's raw tag in place of the image without
    // resolveHtml.
    test('the export writes no align, as 0.2.1 does', () {
      // 0.2.1 writes these two documents this way under default options.
      expect(
        _engine.parse('Text <img align="TOP" src="a.png">\n').toHtml(),
        '<p>Text <img src="a.png" alt="" /></p>\n',
      );
      expect(
        _engine.parse('<img align="TOP" src="a.png">\n').toHtml(),
        '<img align="TOP" src="a.png">\n',
      );
    });
  });
}
