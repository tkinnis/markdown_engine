import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show
        RawAlert,
        RawBlock,
        RawBlockQuote,
        RawDefinitionList,
        RawFootnoteDef,
        RawHeading,
        RawList,
        RawListItem,
        RawParagraph,
        parseBlocks,
        recordedTextSourceMap;
import 'package:markdown_engine/src/text_source_map.dart' show TextSourceMap;
import 'package:test/test.dart';

/// Each recorded text of [blocks] and the blocks they hold, in pre-order: a
/// paragraph's or heading's text, or a definition-list term, with its span
/// and the map its block records.
List<(String, String, SourceSpan, int, Int32List?)> _recordedTexts(
  List<RawBlock> blocks,
) {
  final List<(String, String, SourceSpan, int, Int32List?)> out =
      <(String, String, SourceSpan, int, Int32List?)>[];
  void walk(List<RawBlock> level) {
    for (final RawBlock b in level) {
      switch (b) {
        case RawParagraph():
          out.add(('p', b.rawText, b.span, b.textStartRel, b.textSegs));
        case RawHeading():
          out.add(('h', b.rawText, b.span, b.textStartRel, b.textSegs));
        case RawBlockQuote():
          walk(b.children);
        case RawAlert():
          walk(b.children);
        case RawList():
          walk(b.items);
        case RawListItem():
          walk(b.children);
        case RawFootnoteDef():
          walk(b.children);
        case RawDefinitionList():
          for (final group in b.groups) {
            out.add((
              'term',
              group.termRaw,
              group.span,
              group.termStartRel,
              group.termSegs,
            ));
            for (final List<RawBlock> definition in group.definitions) {
              walk(definition);
            }
          }
        default:
          break;
      }
    }
  }

  walk(blocks);
  return out;
}

void main() {
  group('recorded text maps', () {
    const List<(String, MarkdownOptions)> presets = <(String, MarkdownOptions)>[
      ('default', MarkdownOptions()),
      ('gfm', MarkdownOptions.gfm()),
      ('github', MarkdownOptions.github()),
      ('extended', MarkdownOptions.extended()),
    ];

    // Paragraphs whose text is one source run, two runs and more, each
    // sliced by a task marker, an alert marker line, a definition-list term,
    // link definitions, abbreviation definitions or a setext underline; the
    // one-run texts include ones that start after their block's start.
    const List<String> sources = <String>[
      '- [ ] abc',
      '- [x] abc\n  def',
      '> - [ ] abc\n>   def',
      '> - [x] abc\n>   def\n>   ghi',
      '1. [X] abc\n   def\n   ghi\n   jkl',
      '> [!NOTE]\n> abc',
      '> [!NOTE]\n> abc\n> def',
      '> [!TIP]\n> abc\n> def\n> ghi',
      '> [!WARNING] \n> abc\ndef',
      'Term\n  more\n: def',
      'Term\n  more\n  most\n: def\n  ghi',
      'Term\n: def\n: ghi\n  jkl',
      '> [a]: /u\n> abc',
      '> [a]: /u\n> [b]: /v\n> abc\n> def',
      '- [a]: /u\n  "t"\n  abc\n  def',
      'abc\n  *[HTML]: Hyper\n  def',
      'abc\n  def\n*[HTML]: Hyper\n  ghi',
      '  abc\n*[HTML]: Hyper\ndef',
      '   abc *x*\n*[A]: b\n*[B]: c\nA',
      '> abc\n> def\n> ===',
      '> [a]: /u\n> abc\n> def\n> ---',
      '> abc\ndef',
      '> abc\ndef\n> ghi',
      '-\tabc\n\tdef',
      '[^n]: abc\n    def\n\nx[^n]',
    ];

    test('send every text unit to the source unit it reads (mutations: a '
        'one-run slice starts one unit late; the two-run table maps its second '
        'run one unit early; the line end that joins two runs is left out of '
        'the first; the lines an abbreviation definition leaves are mapped '
        'from their block start, not their text start)', () {
      for (final (String name, MarkdownOptions options) in presets) {
        for (final String source in sources) {
          final String why = '$name: ${source.replaceAll('\n', r'\n')}';
          final List<RawBlock> blocks = parseBlocks(source, options).blocks;
          final List<(String, String, SourceSpan, int, Int32List?)> texts =
              _recordedTexts(blocks);
          expect(texts, isNotEmpty, reason: why);
          for (final (
                String kind,
                String text,
                SourceSpan span,
                int startRel,
                Int32List? segs,
              )
              in texts) {
            final String at = '$why: $kind "${text.replaceAll('\n', r'\n')}"';
            final TextSourceMap? map = recordedTextSourceMap(
              span,
              startRel,
              segs,
            );
            expect(map, isNotNull, reason: at);
            for (int p = 0; p < text.length; p++) {
              final int start = map!.sourceStartOf(p);
              final int end = map.sourceEndOf(p + 1);
              expect(
                source.substring(start, end),
                text[p],
                reason: '$at: unit $p',
              );
            }
          }
        }
      }
    });
  });

  group('link definition lines', () {
    test('a definition spans the lines its label, the line end before its '
        'destination or title, and its title run over, and the next one '
        'starts on the line after it (mutations: line ends in the label '
        'not counted; line ends in the title not counted; the line end '
        'before the title not counted)', () {
      const MarkdownEngine engine = MarkdownEngine();
      final Map<String, List<String>> rows = <String, List<String>>{
        '[a\nb]: /u\n[c]: /v\n\nx': <String>['a b:L1-2', 'c:L3-3'],
        '[a]:\n/u\n[c]: /v\n\nx': <String>['a:L1-2', 'c:L3-3'],
        '[a]: /u "t\nu\nv"\n[c]: /v\n\nx': <String>['a:L1-3', 'c:L4-4'],
        '[a]: /u\n(t\nu)\n[c]: /v\n\nx': <String>['a:L1-3', 'c:L4-4'],
        '> [a\n> b]:\n> /u\n> \'t\n> u\'\n> [c]: /v': <String>[
          'a b:L1-5',
          'c:L6-6',
        ],
        '- [a]: /u "t\\"\n  u"\n  [c]: /v': <String>['a:L1-2', 'c:L3-3'],
      };
      rows.forEach((String source, List<String> want) {
        expect(
          <String>[
            for (final MapEntry<String, MarkdownLinkDefinition> e
                in engine.parse(source).linkDefinitions.entries)
              '${e.key}:L${e.value.span.startLine}-${e.value.span.endLine}',
          ],
          want,
          reason: source.replaceAll('\n', r'\n'),
        );
      });
    });

    test('a definition spans the source of its text, whose start may lie '
        'after its paragraph block start (mutation: the definitions of a '
        'one-run paragraph are mapped from the block start, not the text '
        'start)', () {
      const MarkdownEngine engine = MarkdownEngine();
      final Map<String, List<String>> rows = <String, List<String>>{
        '[a]: /u\n\n[a]': <String>['a:0-7'],
        '  [a]: /u\n\n[a]': <String>['a:2-9'],
        '  [a]: /u\n  [b]: /v\n\n[a][b]': <String>['a:2-9', 'b:12-19'],
        '   [a]:\n/u\n\n[a]': <String>['a:3-10'],
        '> [a]: /u "t"\n\n[a]': <String>['a:2-13'],
        '- x\n\n  [a]: /u\n\n[a]': <String>['a:7-14'],
      };
      rows.forEach((String source, List<String> want) {
        expect(
          <String>[
            for (final MapEntry<String, MarkdownLinkDefinition> e
                in engine.parse(source).linkDefinitions.entries)
              '${e.key}:${e.value.span.startOffset}-${e.value.span.endOffset}',
          ],
          want,
          reason: source.replaceAll('\n', r'\n'),
        );
      });
    });
  });
}
