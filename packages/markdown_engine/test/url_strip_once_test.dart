import 'dart:io';
import 'dart:math' show Random;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/security.dart';
import 'package:test/test.dart';

/// The code units `stripControlAndWhitespaceForUrl` removes, and a few it
/// keeps, from which the generated strings below are drawn.
final List<int> _strippedUnits = <int>[
  for (int c = 0x00; c <= 0x20; c++) c,
  0x7F,
  for (int c = 0x80; c <= 0x9F; c++) c,
  0x00A0,
  0x00AD,
  0x034F,
  0x061C,
  0x1680,
  0x180E,
  for (int c = 0x2000; c <= 0x200F; c++) c,
  for (int c = 0x2028; c <= 0x202F; c++) c,
  0x205F,
  for (int c = 0x2060; c <= 0x206F; c++) c,
  0x3000,
  0xFEFF,
];

const List<int> _keptUnits = <int>[
  0x68, 0x74, 0x70, 0x73, 0x3A, 0x2F, 0x2E, 0x5C, 0x23, 0x3C, 0x3E, 0x43, //
  0x64, 0x61, 0x78, 0x00E9, 0x01A0, 0x2010, 0x2070, 0x3001, 0xFEFE, 0xFF0F,
  0xD83D, 0xDE00, 0xDC00,
];

const List<String> _urlStems = <String>[
  'https://cdn.example.com/a.png',
  '//cdn.example.com/a.png',
  r'\\server\share\a.png',
  'C:/images/a.png',
  r'C:\images\a.png',
  'data:image/png;base64,AAAA',
  '#fragment',
  'relative/path.png',
  'x://host/a.png',
  'javascript:alert(1)',
  'ftp://files.example.com/a.png',
  'file:///etc/passwd',
];

/// Strings mixing stripped and kept code units, and URL stems with stripped
/// units spliced in, from a fixed seed.
List<String> _generatedMixes() {
  final Random random = Random(20261201);
  final List<String> out = <String>[];
  for (int i = 0; i < 4000; i++) {
    final int len = random.nextInt(24);
    final List<int> units = <int>[
      for (int j = 0; j < len; j++)
        random.nextInt(3) == 0
            ? _keptUnits[random.nextInt(_keptUnits.length)]
            : _strippedUnits[random.nextInt(_strippedUnits.length)],
    ];
    out.add(String.fromCharCodes(units));
  }
  for (final String stem in _urlStems) {
    for (int i = 0; i < 200; i++) {
      final StringBuffer b = StringBuffer();
      for (int j = 0; j < stem.length; j++) {
        while (random.nextInt(4) == 0) {
          b.writeCharCode(
            _strippedUnits[random.nextInt(_strippedUnits.length)],
          );
        }
        b.write(stem[j]);
      }
      while (random.nextInt(3) == 0) {
        b.writeCharCode(_strippedUnits[random.nextInt(_strippedUnits.length)]);
      }
      out.add(b.toString());
    }
  }
  return out;
}

Directory _githubInputs() {
  for (final String root in <String>['.', '../..']) {
    final Directory d = Directory('$root/corpus/github/inputs');
    if (d.existsSync()) {
      return d;
    }
  }
  throw StateError('corpus/github/inputs not found');
}

const List<MarkdownOptions> _optionSets = <MarkdownOptions>[
  MarkdownOptions(),
  MarkdownOptions.gfm(),
  MarkdownOptions.commonMark(),
  MarkdownOptions.extended(sanitizeHtml: true),
];

final RegExp _htmlUrlAttribute = RegExp(
  r'''(?:src|href|srcset|longdesc|poster|cite|action)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)''',
  caseSensitive: false,
);

/// Every image source the remote-image walk visits in [doc]: image
/// destinations, picture light sources and picture dark srcset candidates.
List<(String, bool)> _imageSources(MarkdownDocument doc) {
  final List<(String, bool)> out = <(String, bool)>[];

  void inlines(List<MarkdownInlineNode> list) {
    for (final MarkdownInlineNode n in list) {
      switch (n) {
        case ImageNode():
          out.add((n.destination, false));
          inlines(n.children);
        case PictureInlineNode():
          out.add((n.lightSource, false));
          if (n.darkSource.isNotEmpty) {
            out.add((n.darkSource, true));
          }
        case LinkNode():
          inlines(n.children);
        case EmphasisNode():
          inlines(n.children);
        case StrongNode():
          inlines(n.children);
        case StrikethroughNode():
          inlines(n.children);
        case HighlightNode():
          inlines(n.children);
        case SubscriptNode():
          inlines(n.children);
        case SuperscriptNode():
          inlines(n.children);
        case KbdInlineNode():
          inlines(n.children);
        case AbbrInlineNode():
          inlines(n.children);
        default:
          break;
      }
    }
  }

  void blocks(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode b in list) {
      switch (b) {
        case ParagraphNode():
          inlines(b.children);
        case HeadingNode():
          inlines(b.children);
        case BlockQuoteNode():
          blocks(b.children);
        case AlertNode():
          blocks(b.children);
        case ListNode():
          blocks(b.items);
        case ListItemNode():
          blocks(b.children);
        case TableNode():
          for (final TableCellNode c in b.headers) {
            inlines(c.children);
          }
          for (final List<TableCellNode> row in b.rows) {
            for (final TableCellNode c in row) {
              inlines(c.children);
            }
          }
        case DetailsBlockNode():
          inlines(b.summaryInlines);
          blocks(b.children);
        case AlignedBlockNode():
          blocks(b.children);
        case FigureBlockNode():
          blocks(b.children);
          inlines(b.captionInlines);
        case DefinitionListNode():
          for (final DefinitionGroup g in b.groups) {
            inlines(g.term);
            for (final List<MarkdownBlockNode> d in g.definitions) {
              blocks(d);
            }
          }
        case FootnoteDefinitionNode():
          blocks(b.children);
        case FootnoteSectionNode():
          blocks(b.definitions);
        case FrontmatterNode():
        case CodeBlockNode():
        case ThematicBreakNode():
        case HtmlBlockNode():
        case MathBlockNode():
          break;
      }
    }
  }

  blocks(doc.blocks);
  return out;
}

/// The remote image addresses of [doc] computed through the public
/// [isRemoteImageAddress], which strips its argument again: the result the
/// metadata read gives when it does not skip the second strip.
Set<String> _remoteImagesStrippingTwice(
  MarkdownDocument doc,
  MarkdownOptions options,
) {
  final Set<String> out = <String>{};
  void add(String url) {
    if (url.isEmpty) {
      return;
    }
    final String cleaned = stripControlAndWhitespaceForUrl(url);
    if (!isRemoteImageAddress(cleaned)) {
      return;
    }
    if (options.sanitizeUrls &&
        !options.effectiveImageUrlPolicy.isAllowed(cleaned)) {
      return;
    }
    out.add(cleaned);
  }

  for (final (String source, bool isSrcset) in _imageSources(doc)) {
    if (!isSrcset) {
      add(source);
    } else if (!options.sanitizeUrls ||
        isAllowedSrcset(source, options.effectiveImageUrlPolicy)) {
      for (final SrcsetCandidate c in parseSrcsetCandidates(source)) {
        add(c.url);
      }
    }
  }
  return out;
}

List<String> _corpusUrls() {
  final List<String> urls = <String>[];
  for (final FileSystemEntity f in _githubInputs().listSync()) {
    if (f is! File || !f.path.endsWith('.md')) {
      continue;
    }
    final String text = f.readAsStringSync();
    for (final RegExpMatch m in _htmlUrlAttribute.allMatches(text)) {
      String v = m.group(1)!;
      if (v.startsWith('"') || v.startsWith("'")) {
        v = v.substring(1, v.length - 1);
      }
      urls.add(v);
    }
    for (final MarkdownOptions options in _optionSets) {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        text,
        options: options,
      );
      for (final (String source, bool isSrcset) in _imageSources(doc)) {
        urls.add(source);
        if (isSrcset) {
          urls.addAll(
            parseSrcsetCandidates(source).map((SrcsetCandidate c) => c.url),
          );
        }
      }
    }
  }
  return urls;
}

void main() {
  group('remote-image collection strips each address once', () {
    final List<String> corpusUrls = _corpusUrls();
    final List<String> mixes = _generatedMixes();

    test('stripControlAndWhitespaceForUrl is idempotent', () {
      // Mutation: make stripControlAndWhitespaceForUrl write a space in place
      // of each zero-width character instead of dropping it.
      expect(corpusUrls, isNotEmpty);
      for (final String url in <String>[...corpusUrls, ...mixes]) {
        final String once = stripControlAndWhitespaceForUrl(url);
        expect(
          stripControlAndWhitespaceForUrl(once),
          equals(once),
          reason: url.codeUnits.toString(),
        );
      }
    });

    test('the stripped predicate agrees with isRemoteImageAddress', () {
      // Mutation: make isRemoteImageAddress pass its argument to
      // isStrippedRemoteImageAddress without stripping it.
      int remote = 0;
      for (final String url in <String>[...corpusUrls, ...mixes]) {
        final bool expected = isRemoteImageAddress(url);
        if (expected) {
          remote++;
        }
        expect(
          isStrippedRemoteImageAddress(stripControlAndWhitespaceForUrl(url)),
          equals(expected),
          reason: url.codeUnits.toString(),
        );
      }
      expect(remote, greaterThan(100));
    });

    test('remoteImageAddresses matches the strip-twice result', () {
      // Mutation: pass the unstripped url to isStrippedRemoteImageAddress in
      // collectRemoteImagesInto.
      final List<String> sources = <String>[
        for (final FileSystemEntity f in _githubInputs().listSync())
          if (f is File && f.path.endsWith('.md')) f.readAsStringSync(),
        '![a]( https://cdn.example.com/a.png )',
        '![a](<\u200Bhttps://cdn.example.com/b.png>)',
        '![a](\u00ADhttps://cdn.example.com/c.png)',
        '![a](%E2%80%8Bhttps://cdn.example.com/d.png)',
        '![a](&#x200B;https://cdn.example.com/e.png)',
        '![a](&#x7F;//cdn.example.com/f.png)',
        '![a](C:/local/g.png) ![b](&#x200B;C:/local/h.png)',
        '![a](data:image/png;base64,AAAA) ![b](&#xFEFF;data:image/png,BB)',
        '![a](&#x2028;javascript:alert(1)) ![b](&#x3000;#frag)',
        '<picture><source media="(prefers-color-scheme: dark)" '
            'srcset="&#x200B;https://cdn.example.com/dark.png 1x, '
            '//cdn.example.com/dark2.png 2x">'
            '<img src="&#x200B;https://cdn.example.com/light.png"></picture>',
        '![a](https://cdn.example.com/dup.png) '
            '![b](\u200Bhttps://cdn.example.com/dup.png)',
      ];
      int checked = 0;
      for (final String source in sources) {
        for (final MarkdownOptions options in _optionSets) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: options,
          );
          final List<String> actual = doc.remoteImageAddresses;
          expect(actual.toSet().length, equals(actual.length));
          expect(
            actual,
            unorderedEquals(_remoteImagesStrippingTwice(doc, options)),
            reason: source.length > 80 ? source.substring(0, 80) : source,
          );
          checked += actual.length;
        }
      }
      expect(checked, greaterThan(20));
    });
  });
}
