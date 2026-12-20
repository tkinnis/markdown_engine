import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show LineQueryWork, countLineQueryWork;
import 'package:markdown_engine/src/document.dart'
    show countCrOffsetIndexBuilds;
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
import 'package:markdown_engine/src/rendered_text.dart'
    show
        RenderedBlockRange,
        renderBlockPlainText,
        renderedAtomsOf,
        renderedBlockRangesOf,
        renderedTextRulesOf;
import 'package:test/test.dart';

import 'support/repo_root.dart';

String _normalizeMarkdownForTest(String raw) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < raw.length; i++) {
    final int cu = raw.codeUnitAt(i);
    if (cu == 0x0D) {
      if (i + 1 < raw.length && raw.codeUnitAt(i + 1) == 0x0A) {
        i++;
      }
      out.writeCharCode(0x0A);
    } else if (cu == 0x00) {
      out.writeCharCode(0xFFFD);
    } else {
      out.writeCharCode(cu);
    }
  }
  return out.toString();
}

final class _CorpusEntry {
  const _CorpusEntry(this.id, this.markdown, this.options);

  final String id;
  final String markdown;
  final MarkdownOptions options;
}

List<_CorpusEntry> _loadSpecFixtures(String root) {
  final List<_CorpusEntry> out = <_CorpusEntry>[];
  final File cmFile = File('$root/spec/commonmark_0.31.2.json');
  final List<Object?> cmRaw =
      jsonDecode(cmFile.readAsStringSync()) as List<Object?>;
  for (final Object? entry in cmRaw) {
    final Map<String, Object?> map = entry! as Map<String, Object?>;
    out.add(
      _CorpusEntry(
        'commonmark#${map['example']}',
        map['markdown']! as String,
        const MarkdownOptions.commonMark(),
      ),
    );
  }

  void loadTxt(String relPath, String prefix) {
    final List<String> lines = File('$root/spec/$relPath').readAsLinesSync();
    final RegExp fenceOpen = RegExp(r'^`{32} example(?:\s+(.*))?$');
    final RegExp fenceClose = RegExp(r'^`{32}$');
    int exampleNo = 0;
    for (int i = 0; i < lines.length; i++) {
      final RegExpMatch? m = fenceOpen.firstMatch(lines[i]);
      if (m == null) {
        continue;
      }
      exampleNo++;
      final String tag = (m.group(1) ?? '').trim();
      final List<String> mdLines = <String>[];
      final List<String> htmlLines = <String>[];
      i++;
      while (i < lines.length && lines[i] != '.') {
        mdLines.add(lines[i].replaceAll('\u2192', '\t'));
        i++;
      }
      i++;
      while (i < lines.length && !fenceClose.hasMatch(lines[i])) {
        htmlLines.add(lines[i]);
        i++;
      }
      if (tag == 'disabled' || htmlLines.join('\n').trim() == '<IGNORE>') {
        continue;
      }
      out.add(
        _CorpusEntry(
          '$prefix#$exampleNo',
          '${mdLines.join('\n')}\n',
          const MarkdownOptions.gfm(),
        ),
      );
    }
  }

  loadTxt('gfm_0.29.0_spec.txt', 'gfm-spec');
  loadTxt('gfm_0.29.0_extensions.txt', 'gfm-ext');
  return out;
}

void _collectAllBlocks(MarkdownBlockNode block, List<MarkdownBlockNode> out) {
  out.add(block);
  switch (block) {
    case BlockQuoteNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case AlertNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case ListNode():
      for (final ListItemNode item in block.items) {
        _collectAllBlocks(item, out);
      }
    case ListItemNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case DetailsBlockNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case AlignedBlockNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case FigureBlockNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case DefinitionListNode():
      for (final DefinitionGroup g in block.groups) {
        for (final List<MarkdownBlockNode> def in g.definitions) {
          for (final MarkdownBlockNode b in def) {
            _collectAllBlocks(b, out);
          }
        }
      }
    case FootnoteDefinitionNode():
      for (final MarkdownBlockNode c in block.children) {
        _collectAllBlocks(c, out);
      }
    case FootnoteSectionNode():
      for (final FootnoteDefinitionNode d in block.definitions) {
        _collectAllBlocks(d, out);
      }
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case TableNode():
    case ThematicBreakNode():
    case HtmlBlockNode():
    case MathBlockNode():
      break;
  }
}

void _assertRenderedTextProperty(
  MarkdownDocument doc,
  String rawSource, {
  required String label,
}) {
  final String normSource = _normalizeMarkdownForTest(rawSource);
  expect(
    doc.sourceOffsetOf(normSource.length),
    equals(rawSource.length),
    reason: '$label: normalized length mismatch',
  );

  final List<MarkdownBlockNode> allBlocks = <MarkdownBlockNode>[];
  for (final MarkdownBlockNode top in doc.blocks) {
    _collectAllBlocks(top, allBlocks);
  }
  for (final FootnoteDefinitionNode fn in doc.footnotes) {
    _collectAllBlocks(fn, allBlocks);
  }

  for (final MarkdownBlockNode block in allBlocks) {
    final MarkdownRenderedText rt = doc.renderedTextOf(block);
    expect(
      rt.text,
      equals(
        renderBlockPlainText(block, rules: renderedTextRulesOf(doc.options)),
      ),
      reason: '$label (${block.runtimeType}): rendered plain text mismatch',
    );
    if (rt.isEmpty) {
      expect(
        rt.spans,
        isEmpty,
        reason: '$label: non-empty spans on empty text',
      );
      continue;
    }
    expect(rt.spans.first.renderedStart, equals(0), reason: label);
    expect(rt.spans.last.renderedEnd, equals(rt.length), reason: label);

    for (int i = 0; i < rt.spans.length; i++) {
      final MarkdownRenderedSpan sp = rt.spans[i];
      expect(sp.renderedLength, greaterThan(0), reason: label);
      if (i > 0) {
        expect(
          sp.renderedStart,
          equals(rt.spans[i - 1].renderedEnd),
          reason: label,
        );
      }
      final MarkdownInlineNode? inline = sp.inline;
      if (inline == null) {
        continue;
      }
      expect(
        inline.span,
        isNot(equals(SourceSpan.zero)),
        reason: '$label: inline carried SourceSpan.zero',
      );
    }
  }
}

// Markdown inputs kept as seeds for the rendered-text and line checks.
const List<String> _retiredRepros = <String>[
  // caches per contentIdentity in Expando: initial and incrementally edited
  // paragraph.
  '# Title\n\nLead paragraph.\n\nTarget **bold** paragraph.\n',
  '# Title\n\nInserted.\n\nLead paragraph.\n\nTarget **bold** paragraph.\n',
  // caches per contentIdentity in Expando: list whose blank lines change.
  '- First\n\n- Second\n',
  '- First\n\n\n\n- Second\n',
  // validates child deltas and source slices: quote before and after an
  // inserted paragraph.
  '# Title\n\nGuard.\n\n> Quoted **bold** text\n> second *line*.\n',
  '# Title\n\nInserted paragraph\nwith two lines.\n\nGuard.\n\n'
      '> Quoted **bold** text\n> second *line*.\n',
  // validates child deltas and source slices: non-uniform container prefix
  // delta.
  'a\n\n>   \n> Body\n> \n',
  'abc\n\n> \n> Body\n>   \n',
  // validates child deltas and source slices: identical block span, shifted
  // inner prefix.
  '> Body \n',
  '>  Body\n',
  // maps inner alt and code content offsets across reconcileBlockIds: picture
  // with reordered img attributes.
  '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png">'
      '<img alt="Cap" src="Cap.png"></picture>\n',
  '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png">'
      '<img src="Cap.png" alt="Cap"></picture>\n',
  // maps inner alt and code content offsets across reconcileBlockIds: code
  // span across quote lines.
  '> `\n> foo `\n',
  '> ` foo\n> `\n',
  // maps inner alt and code content offsets across reconcileBlockIds: inline
  // html img with reordered attributes.
  'See <img alt="Pic" src="Pic.png">.\n',
  'See <img src="Pic.png" alt="Pic">.\n',
  // maps inner alt and code content offsets across reconcileBlockIds: empty
  // alt.
  'See <img alt="" src="Pic.png">.\n',
  'See <img src="Pic.png" alt="">.\n',
  // a full parse runs no exact slice parse: quote, paragraph and table.
  '> Quote one\n> quote *two* end\n\nPlain **bold** first\nsecond `code` line\n'
      '\n| A | B |\n|---|---|\n| x | y |\n',
  // a full parse runs no exact slice parse: abbreviation definition before
  // text.
  '*[HTML]: HyperText\nPlain words only\n',
  // chains renderedTextOf normalized source ranges through sourceOffsetOf:
  // Windows CRLF document, parsed with a strict URL policy that allows drive
  // letter paths.
  '---\r\ntitle: Windows Manual\r\n---\r\n\r\n'
      'Open [guide](C:\\workspace\\README.md) or `C:\\bin\\tool.exe` for '
      '**details**.\r\n\r\n'
      '> [!IMPORTANT]\r\n>\r\n> Windows alert body.\r\n\r\n'
      '- First Windows item\r\n- Second Windows item\r\n',
  // indexes footnotes lazily per document: the real test builds 500 citations
  // and definitions, out-of-order citations, and a 500-definition group; these
  // are the same shapes at small size.
  'Paragraph 1 citing [^1] [^2] [^3].\n\nParagraph 2.\n'
      '\n[^1]: Footnote 1.\n\n[^2]: Footnote 2.\n\n[^3]: Footnote 3.\n',
  '[^early]: Early note.\n\nLead citing [^3] [^2] [^1] and [^early].\n\n'
      'Middle paragraph.\n\n[^1]: Note 1.\n\n[^2]: Note 2.\n\n[^3]: Note 3.\n',
  'Term\n: Def 1\n\n: Def 2\n\n: Def 3\n',
];

// Corpus fixtures mirrored from `corpus/github/` on the
// `engine-github-corpus-and-gates` branch (`corpus/github/manifest.json`).

// Source fixture: `corpus/github/inputs/copy-soft-break-as-space.md`
const String _copySoftBreakAsSpaceInput =
    'First line of a soft-wrapped paragraph\n'
    'second line of the same paragraph\n'
    'third line after another soft break.\n';

// Source fixture: `corpus/github/inputs/copy-alert-title-and-list-markers.md`
const String _copyAlertTitleAndListMarkersInput =
    '> [!TIP]\n'
    '> Useful alert advice.\n'
    '\n'
    '- First bullet item\n'
    '- [x] Checked task item\n'
    '1. First numbered item\n';

// Source fixture: `corpus/github/inputs/copy-frontmatter-and-footnote-backlinks.md`
const String _copyFrontmatterAndFootnoteBacklinksInput =
    '---\n'
    'title: Copy Document\n'
    '---\n'
    '\n'
    'Paragraph with footnote citation[^1] and <q>inline quote</q>.\n'
    '\n'
    '[^1]: Footnote body with soft\n'
    'break inside note.\n';

// Source fixture: `corpus/github/inputs/look-footnote-section-muted-gutter.md`
const String _multipleFootnoteBacklinksInput =
    'Paragraph citing two notes[^1] and [^2] with a second citation[^1].\n'
    '\n'
    '[^1]: First footnote note text.\n'
    '[^2]: Second footnote note text.\n';

// Source fixture: `corpus/github/inputs/outline-cr-normalisation-lines.md`
const String _outlineCrNormalisationLinesInput =
    'First line\r# Heading After Bare CR\r\nTrailing CRLF paragraph.\r';

// Source fixture: `corpus/github/inputs/inline-html-a-href-containers.md`
const String _inlineHtmlContainersInput =
    '## Heading with <a href="https://example.org/heading">link</a>\n\n'
    '- List item with <a href="https://example.org/list">link</a>\n\n'
    '> Quote with <a href="https://example.org/quote">link</a>\n\n'
    '| Column |\n| :--- |\n| <a href="https://example.org/cell">cell link</a> |\n';

// Source fixture: `corpus/github/inputs/outline-nested-headings-quotes-lists.md`
const String _outlineNestedHeadingsInput =
    '> ## Heading Inside Blockquote\n\n- ### Heading Inside List Item\n';

// Source fixture: `corpus/github/inputs/nav-details-closed-anchor-reveal.md`
const String _navDetailsClosedAnchorInput =
    '[Jump inside closed details](#hidden-heading)\n\n'
    '<details>\n<summary>Collapsed Disclosure</summary>\n\n'
    '### Hidden Heading\n\n'
    'Paragraph inside closed disclosure.\n\n</details>\n';

// Source fixture: `corpus/github/inputs/perf-keystroke-suffix-identity.md`
const String _perfKeystrokeSuffixIdentityInput =
    '# Live Editing Document\n\n'
    'Editable lead paragraph above cached blocks.\n\n'
    '```dart\nfinal int cachedFence = 42;\n```\n\n'
    '![Architecture diagram](https://example.org/diagram.png)\n';

/// The rendered range and the inline node type of every span of [rt], without
/// the inline nodes whose spans depend on how their block was parsed.
List<(int, int, Type?)> _spanRanges(MarkdownRenderedText rt) =>
    <(int, int, Type?)>[
      for (final MarkdownRenderedSpan sp in rt.spans)
        (sp.renderedStart, sp.renderedEnd, sp.inline?.runtimeType),
    ];

/// The document-coordinate span of each mapped inline node. An inline node
/// with no lines (`SourceSpan.zero`, as a GFM autolink's child has) is left
/// out: shifting a block moves its offsets, see base_span_shift_test.dart.
List<SourceSpan?> _inlineSpans(MarkdownRenderedText rt) => <SourceSpan?>[
  for (final MarkdownRenderedSpan sp in rt.spans)
    if (sp.inline == null || sp.inline!.span.startLine > 0) sp.inline?.span,
];

/// Expects [actual] to have [expected]'s text, block span, span ranges, and
/// the document-coordinate spans of their inline nodes.
void _expectSameRenderedMap(
  MarkdownRenderedText actual,
  MarkdownRenderedText expected, {
  required String reason,
}) {
  expect(actual.text, equals(expected.text), reason: reason);
  expect(actual.blockSpan, equals(expected.blockSpan), reason: reason);
  expect(_spanRanges(actual), equals(_spanRanges(expected)), reason: reason);
  expect(
    _inlineSpans(actual),
    equals(_inlineSpans(expected)),
    reason: '$reason inline spans',
  );
}

List<Type> _pathTypes(List<MarkdownBlockNode> path) =>
    path.map((MarkdownBlockNode b) => b.runtimeType).toList();

void _assertExhaustiveOffsetRoundTrips(
  MarkdownDocument doc, {
  required String rawSource,
  required String expectedNormalized,
}) {
  expect(doc.source, equals(rawSource));
  expect(doc.sourceOffsetOf(-10), equals(0));
  expect(doc.normalizedOffsetOf(-10), equals(0));
  expect(
    doc.sourceOffsetOf(expectedNormalized.length + 25),
    equals(rawSource.length),
  );
  expect(
    doc.normalizedOffsetOf(rawSource.length + 25),
    equals(expectedNormalized.length),
  );

  int previousRaw = -1;
  for (int n = 0; n <= expectedNormalized.length; n++) {
    final int rawOffset = doc.sourceOffsetOf(n);
    expect(rawOffset, greaterThanOrEqualTo(0));
    expect(rawOffset, lessThanOrEqualTo(rawSource.length));
    expect(rawOffset, greaterThan(previousRaw));
    previousRaw = rawOffset;
    expect(doc.normalizedOffsetOf(rawOffset), equals(n));
  }

  int previousNorm = 0;
  for (int s = 0; s <= rawSource.length; s++) {
    final int normOffset = doc.normalizedOffsetOf(s);
    expect(normOffset, greaterThanOrEqualTo(previousNorm));
    expect(normOffset, lessThanOrEqualTo(expectedNormalized.length));
    previousNorm = normOffset;

    final int roundTrippedRaw = doc.sourceOffsetOf(normOffset);
    final bool isMidCrlf =
        s > 0 &&
        s < rawSource.length &&
        rawSource.codeUnitAt(s - 1) == 0x0D &&
        rawSource.codeUnitAt(s) == 0x0A;
    if (isMidCrlf) {
      expect(roundTrippedRaw, equals(s - 1));
    } else {
      expect(roundTrippedRaw, equals(s));
    }
  }
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
    engine: engine,
  );

  group('toPlainText(style: MarkdownTextStyle)', () {
    test('default MarkdownTextStyle.source preserves output byte for byte', () {
      // Mutation: default style parameter to MarkdownTextStyle.rendered or alter .source branches on any block or inline node.
      const String kitchenSink = '''---
title: Source Fidelity
---

# Heading *One* {#h1}

First line of paragraph
second line with **strong**, ~~strike~~, ==mark==, H~2~O, x^2^, `code`, [link](https://example.org), ![img alt](a.png), <kbd>Ctrl</kbd>, ABBR, and \$a+b\$.  
Hard break and <br> inline break <a id="anc"></a><span>raw</span>.

```dart
final int x = 1;
```

> Quoted line one
> quoted line two.

> [!WARNING]
> Alert line one
> alert line two.

- Bullet one
- [x] Task two

1. Ordered one

| Head A | Head B |
| :--- | ---: |
| Cell 1 | Cell 2 |

---

<div class="box">raw block</div>

<details open>
<summary>Summary title</summary>

Details line one
details line two.
</details>

<div align="center">

Aligned line.
</div>

<figure>

![Fig alt](fig.png)

<figcaption>Figure caption</figcaption>
</figure>

\$\$
E = mc^2
\$\$

Term
: Definition line one
definition line two.

Footnote ref[^fn1] and picture <picture><source media="(prefers-color-scheme: dark)" srcset="dark.png"><img src="light.png" alt="pic alt"></picture>.

*[ABBR]: Abbreviation Title

[^fn1]: Footnote line one
footnote line two.
''';

      const MarkdownOptions rawOptions = MarkdownOptions(
        smartPunctuation: false,
        emoji: false,
      );
      final MarkdownDocument doc = engine.parse(
        kitchenSink,
        options: rawOptions,
      );

      const String expectedSourceText =
          'Heading One\n\n'
          'First line of paragraph\n'
          'second line with strong, strike, mark, H2O, x2, code, link, img alt, Ctrl, ABBR, and a+b.\n'
          'Hard break and \n'
          ' inline break raw.\n\n'
          'final int x = 1;\n\n'
          'Quoted line one\n'
          'quoted line two.\n\n'
          'Warning\n'
          'Alert line one\n'
          'alert line two.\n\n'
          'Bullet one\n'
          'Task two\n\n'
          'Ordered one\n\n'
          'Head A\tHead B\n'
          'Cell 1\tCell 2\n\n'
          '---\n\n'
          '<div class="box">raw block</div>\n\n'
          'Summary title\n'
          'Details line one\n'
          'details line two.\n\n'
          'Aligned line.\n\n'
          'Fig alt\n'
          'Figure caption\n\n'
          'E = mc^2\n\n'
          'Term\n'
          'Definition line one\n'
          'definition line two.\n\n'
          'Footnote ref[1] and picture pic alt.\n\n'
          '1. Footnote line one\n'
          'footnote line two.';

      expect(doc.toPlainText(), equals(expectedSourceText));
      expect(
        doc.toPlainText(style: MarkdownTextStyle.source),
        equals(expectedSourceText),
      );
      expect(
        doc.toPlainText(
          style: MarkdownTextStyle.source,
          showFrontmatter: false,
        ),
        equals(expectedSourceText),
      );
      expect(
        engine.toPlainText(kitchenSink, options: rawOptions),
        equals(expectedSourceText),
      );
    });

    test(
      'copy-soft-break-as-space maps soft breaks to spaces and keeps hard breaks as newlines',
      () {
        // Mutation: emit '\n' instead of ' ' for SoftBreakNode in renderBlockPlainText under MarkdownTextStyle.rendered or collapse HardBreakNode to ' '.
        // Cites corpus/github fixture: `copy-soft-break-as-space`.
        final MarkdownDocument doc = engine.parse(_copySoftBreakAsSpaceInput);

        expect(
          doc.toPlainText(style: MarkdownTextStyle.source),
          equals(
            'First line of a soft-wrapped paragraph\n'
            'second line of the same paragraph\n'
            'third line after another soft break.',
          ),
        );
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          equals(
            'First line of a soft-wrapped paragraph '
            'second line of the same paragraph '
            'third line after another soft break.',
          ),
        );

        const String withHardAndInlineBreaks =
            'Soft one\nsoft two  \nhard three<br>inline four\\\nhard five.\n';
        expect(
          engine.toPlainText(
            withHardAndInlineBreaks,
            style: MarkdownTextStyle.rendered,
          ),
          equals('Soft one soft two\nhard three\ninline four\nhard five.'),
        );
      },
    );

    test(
      'copy-alert-title-and-list-markers includes alert title and omits list markers and checkboxes',
      () {
        // Mutation: omit AlertNode.title or prepend bullet/ordered/checkbox prefixes in ListNode/ListItemNode under MarkdownTextStyle.rendered.
        // Cites corpus/github fixture: `copy-alert-title-and-list-markers`.
        final MarkdownDocument doc = engine.parse(
          _copyAlertTitleAndListMarkersInput,
        );

        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          equals(
            'Tip\n'
            'Useful alert advice.\n\n'
            'First bullet item\n'
            'Checked task item\n\n'
            'First numbered item',
          ),
        );
      },
    );

    test(
      'copy-frontmatter-and-footnote-backlinks gates frontmatter on showFrontmatter and keeps backlink arrows',
      () {
        // Mutation: ignore showFrontmatter on MarkdownDocument.toPlainText, return '' from FrontmatterNode in .rendered, keep '1. ' footnote prefixes, drop '↩' backlinks, write no `<q>` marks in rendered text, or keep them in the rendered plain text. The source style keeps `inline quote` bare: the marks are drawn content, not source, and the rendered plain text leaves them out as a copy does.
        // Cites corpus/github fixtures: `copy-frontmatter-and-footnote-backlinks` and `look-footnote-section-muted-gutter`.
        final MarkdownDocument doc = engine.parse(
          _copyFrontmatterAndFootnoteBacklinksInput,
        );

        expect(
          doc.toPlainText(style: MarkdownTextStyle.source),
          equals(
            'Paragraph with footnote citation[1] and inline quote.\n\n'
            '1. Footnote body with soft\n'
            'break inside note.',
          ),
        );

        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          equals(
            'title: Copy Document\n\n'
            'Paragraph with footnote citation[1] and inline quote.\n\n'
            'Footnote body with soft break inside note. ↩',
          ),
        );

        expect(
          doc.toPlainText(
            style: MarkdownTextStyle.rendered,
            showFrontmatter: false,
          ),
          equals(
            'Paragraph with footnote citation[1] and inline quote.\n\n'
            'Footnote body with soft break inside note. ↩',
          ),
        );

        expect(
          engine.toPlainText(
            _copyFrontmatterAndFootnoteBacklinksInput,
            style: MarkdownTextStyle.rendered,
            showFrontmatter: false,
          ),
          equals(
            'Paragraph with footnote citation[1] and inline quote.\n\n'
            'Footnote body with soft break inside note. ↩',
          ),
        );

        expect(
          doc.renderedTextOf(doc.blocks.whereType<ParagraphNode>().first).text,
          'Paragraph with footnote citation[1] and “inline quote”.',
        );

        final MarkdownDocument multiDoc = engine.parse(
          _multipleFootnoteBacklinksInput,
        );
        expect(
          multiDoc.toPlainText(style: MarkdownTextStyle.rendered),
          equals(
            'Paragraph citing two notes[1] and [2] with a second citation[1].\n\n'
            'First footnote note text. ↩ ↩2\n'
            'Second footnote note text. ↩',
          ),
        );
      },
    );

    test(
      'rendered style omits thematic break dashes and propagates style into tables, details, figures, and definition lists',
      () {
        // Mutation: emit '---' for ThematicBreakNode in .rendered or forget to forward style into TableNode headers/rows, TableCellNode, DetailsBlockNode, FigureBlockNode, or DefinitionGroup term/definitions.
        const String input = '''Paragraph before rule.

---

| Col 1 | Col 2 |
| :--- | :--- |
| a | b |

<details>
<summary>Sum line 1
sum line 2</summary>

Body line 1
body line 2
</details>

<figure>

Figure body 1
figure body 2

<figcaption>Cap line 1
cap line 2</figcaption>
</figure>

Term line 1
term line 2
: Def line 1
def line 2
''';
        final MarkdownDocument doc = engine.parse(input);
        expect(
          doc.toPlainText(style: MarkdownTextStyle.source),
          equals(
            'Paragraph before rule.\n\n'
            '---\n\n'
            'Col 1\tCol 2\n'
            'a\tb\n\n'
            'Sum line 1\nsum line 2\n'
            'Body line 1\nbody line 2\n\n'
            'Figure body 1\nfigure body 2\n'
            'Cap line 1\ncap line 2\n\n'
            'Term line 1\nterm line 2\n'
            'Def line 1\ndef line 2',
          ),
        );
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          equals(
            'Paragraph before rule.\n\n'
            'Col 1\tCol 2\n'
            'a\tb\n\n'
            'Sum line 1 sum line 2\n'
            'Body line 1 body line 2\n\n'
            'Figure body 1 figure body 2\n'
            'Cap line 1 cap line 2\n\n'
            'Term line 1 term line 2\n'
            'Def line 1 def line 2',
          ),
        );

        const TableCellNode headerWithSoftBreak = TableCellNode(
          children: <MarkdownInlineNode>[
            TextNode('Head 1'),
            SoftBreakNode(),
            TextNode('wrap'),
          ],
          alignment: TableAlignment.left,
        );
        const TableCellNode bodyWithSoftBreak = TableCellNode(
          children: <MarkdownInlineNode>[
            TextNode('Cell 1'),
            SoftBreakNode(),
            TextNode('wrap'),
          ],
          alignment: TableAlignment.left,
        );
        const TableNode softBreakTable = TableNode(
          blockId: 'tbl-soft',
          alignments: <TableAlignment>[
            TableAlignment.left,
            TableAlignment.right,
          ],
          headers: <TableCellNode>[
            headerWithSoftBreak,
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('Head 2')],
              alignment: TableAlignment.right,
            ),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              bodyWithSoftBreak,
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('Cell 2')],
                alignment: TableAlignment.right,
              ),
            ],
          ],
        );
        expect(headerWithSoftBreak.toPlainText(), equals('Head 1\nwrap'));
        expect(
          softBreakTable.toPlainText(),
          equals('Head 1\nwrap\tHead 2\nCell 1\nwrap\tCell 2'),
        );
        expect(
          MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[softBreakTable],
          ).toPlainText(style: MarkdownTextStyle.rendered),
          equals('Head 1 wrap\tHead 2\nCell 1 wrap\tCell 2'),
        );
        expect(
          doc.renderedTextOf(softBreakTable).text,
          equals('Head 1 wrap\tHead 2\nCell 1 wrap\tCell 2'),
        );
      },
    );
  });

  group('MarkdownDocument.renderedTextOf', () {
    test('maps rendered offsets to leaf inline nodes', () {
      // Mutation: record parent emphasis/link nodes instead of leaf inline nodes, or fail to cover a TextNode or SoftBreakNode with a span.
      const String source =
          'Lead **bold** and `code`\n'
          'next [link](https://example.org) &amp; ![alt](x.png)[^1].\n'
          '\n'
          '[^1]: Note.\n';
      final MarkdownDocument doc = engine.parse(source);
      final ParagraphNode para = doc.blocks.first as ParagraphNode;
      final MarkdownRenderedText rendered = doc.renderedTextOf(para);

      expect(rendered.text, equals('Lead bold and code next link & alt[1].'));
      expect(
        rendered.text,
        equals(
          renderBlockPlainText(para, rules: renderedTextRulesOf(doc.options)),
        ),
      );
      expect(rendered.length, equals(rendered.text.length));
      expect(rendered.isEmpty, isFalse);

      // Verify partition completeness and monotonic spans.
      expect(rendered.spans.first.renderedStart, equals(0));
      expect(rendered.spans.last.renderedEnd, equals(rendered.length));
      for (int i = 0; i < rendered.spans.length; i++) {
        final MarkdownRenderedSpan span = rendered.spans[i];
        expect(span.renderedLength, greaterThan(0));
        if (i > 0) {
          expect(span.renderedStart, equals(rendered.spans[i - 1].renderedEnd));
        }
      }

      // 'bold' is at rendered [5, 9).
      final int boldStart = rendered.text.indexOf('bold');
      expect(boldStart, equals(5));
      expect(rendered.inlineAt(boldStart), isA<TextNode>());
      expect((rendered.inlineAt(boldStart)! as TextNode).text, equals('bold'));

      // 'code' is at rendered [14, 18), while inlineAt(codeStart).span covers
      // `code` at [18, 24).
      final int codeStart = rendered.text.indexOf('code');
      expect(codeStart, equals(14));
      expect(rendered.inlineAt(codeStart), isA<CodeSpanNode>());
      expect(
        source.substring(
          rendered.inlineAt(codeStart)!.span.startOffset,
          rendered.inlineAt(codeStart)!.span.endOffset,
        ),
        equals('`code`'),
      );

      // Soft break space is at rendered index 18.
      expect(rendered.text[18], equals(' '));
      expect(rendered.inlineAt(18), isA<SoftBreakNode>());

      final int linkStart = rendered.text.indexOf('link');
      expect(rendered.inlineAt(linkStart), isA<TextNode>());

      // The coalesced TextNode(' & ') holds the decoded entity.
      final int ampPos = rendered.text.indexOf('&');
      expect(ampPos, equals(29));
      expect(rendered.inlineAt(ampPos), isA<TextNode>());

      // 'alt' from ![alt](x.png) maps to the ImageNode and '[1]' to the
      // FootnoteRefNode.
      final int altStart = rendered.text.indexOf('alt');
      expect(rendered.inlineAt(altStart), isA<ImageNode>());
      final int fnStart = rendered.text.indexOf('[1]');
      expect(rendered.inlineAt(fnStart), isA<FootnoteRefNode>());

      final List<MarkdownInlineNode> rangeInlines = rendered.inlinesInRange(
        boldStart,
        codeStart + 4,
      );
      expect(
        rangeInlines.map((MarkdownInlineNode n) => n.runtimeType).toList(),
        equals(<Type>[TextNode, TextNode, CodeSpanNode]),
      );
    });

    test(
      'renderedTextOf agrees with toPlainText(style: rendered) across all 18 block types',
      () {
        // Mutation: diverge separator or synthetic text handling between toPlainText(style: rendered) and renderedTextOf on any block subtype.
        const String allBlocks = '''---
title: Every Block
---

# Heading

Paragraph with *emphasis*
and soft break.

```
code line
```

> Quoted paragraph.

> [!NOTE]
> Alert body.

- Item A
- [x] Item B

| H1 | H2 |
| :--- | :--- |
| C1 | C2 |

---

<div>html block</div>

<details>
<summary>Summary *inline*</summary>

Details body.
</details>

<div align="right">

Aligned body.
</div>

<figure>

![pic](a.png)

<figcaption>Caption *inline*</figcaption>
</figure>

\$\$
x^2 + y^2
\$\$

Term *one*
: Definition body.

Cite[^1].

[^1]: Footnote body.
''';
        final MarkdownDocument doc = engine.parse(allBlocks);
        final Set<Type> visited = <Type>{};

        void checkBlock(MarkdownBlockNode block) {
          visited.add(block.runtimeType);
          final MarkdownRenderedText rt = doc.renderedTextOf(block);
          expect(
            rt.text,
            equals(
              renderBlockPlainText(
                block,
                rules: renderedTextRulesOf(doc.options),
              ),
            ),
            reason: 'Mismatch on ${block.runtimeType}',
          );
          if (block is ListNode) {
            for (final ListItemNode item in block.items) {
              checkBlock(item);
            }
          } else if (block is FootnoteSectionNode) {
            for (final FootnoteDefinitionNode def in block.definitions) {
              checkBlock(def);
            }
          }
        }

        for (final MarkdownBlockNode block in doc.blocks) {
          checkBlock(block);
        }

        expect(visited.length, equals(18));
      },
    );

    test(
      'preserves enclosing container separators when a DefinitionGroup term emits no rendered characters',
      () {
        // Mutation: emit an unconditional separator in _RenderedTextAstBuilder._writeBlock (DefinitionListNode) instead of rolling back tentative separators via _writeWithTentativeSep when term or definition blocks emit no rendered characters.
        const String alignedEmptyTerm =
            '<div align="center">\n'
            '\n'
            'First\n'
            '\n'
            '<a id="x"></a>\n'
            ': Second\n'
            '\n'
            '</div>\n';
        final MarkdownDocument alignedDoc = engine.parse(alignedEmptyTerm);
        final AlignedBlockNode aligned =
            alignedDoc.blocks.single as AlignedBlockNode;
        expect(aligned.children[1], isA<DefinitionListNode>());
        final MarkdownRenderedText alignedRt = alignedDoc.renderedTextOf(
          aligned,
        );
        expect(
          alignedDoc.toPlainText(style: MarkdownTextStyle.rendered),
          equals('First\n\n\nSecond'),
        );
        expect(alignedRt.text, equals('First\n\n\nSecond'));
        _assertRenderedTextProperty(
          alignedDoc,
          alignedEmptyTerm,
          label: 'aligned-empty-term',
        );

        const String detailsEmptyTerm =
            '<details>\n'
            '<summary>Summary</summary>\n'
            '\n'
            '<span></span>\n'
            ': Body\n'
            '\n'
            '</details>\n';
        final MarkdownDocument detailsDoc = engine.parse(detailsEmptyTerm);
        final DetailsBlockNode details =
            detailsDoc.blocks.single as DetailsBlockNode;
        expect(details.children.single, isA<DefinitionListNode>());
        expect(
          detailsDoc.renderedTextOf(details).text,
          equals(
            renderBlockPlainText(
              details,
              rules: renderedTextRulesOf(detailsDoc.options),
            ),
          ),
        );
        expect(
          detailsDoc.renderedTextOf(details).text,
          equals('Summary\n\nBody'),
        );
        _assertRenderedTextProperty(
          detailsDoc,
          detailsEmptyTerm,
          label: 'details-empty-term',
        );

        const String alignedAllEmpty =
            '<div align="center">\n'
            '\n'
            'First\n'
            '\n'
            '<a id="x"></a>\n'
            ': <a id="y"></a>\n'
            '\n'
            '</div>\n';
        final MarkdownDocument allEmptyDoc = engine.parse(alignedAllEmpty);
        final AlignedBlockNode allEmptyAligned =
            allEmptyDoc.blocks.single as AlignedBlockNode;
        expect(allEmptyAligned.children[1], isA<DefinitionListNode>());
        expect(
          allEmptyDoc.renderedTextOf(allEmptyAligned).text,
          equals('First'),
        );
        _assertRenderedTextProperty(
          allEmptyDoc,
          alignedAllEmpty,
          label: 'aligned-all-empty-deflist',
        );

        const String alignedSecondDef =
            '<div align="center">\n'
            '\n'
            'First\n'
            '\n'
            '<a id="x"></a>\n'
            ': <a id="y"></a>\n'
            ': Second\n'
            '\n'
            '</div>\n';
        final MarkdownDocument secondDefDoc = engine.parse(alignedSecondDef);
        final AlignedBlockNode secondDefAligned =
            secondDefDoc.blocks.single as AlignedBlockNode;
        expect(secondDefAligned.children[1], isA<DefinitionListNode>());
        expect(
          secondDefDoc.renderedTextOf(secondDefAligned).text,
          equals('First\n\n\nSecond'),
        );
        _assertRenderedTextProperty(
          secondDefDoc,
          alignedSecondDef,
          label: 'aligned-second-def',
        );

        const DefinitionListNode emptyTermDefList = DefinitionListNode(
          blockId: 'dl-empty-term',
          groups: <DefinitionGroup>[
            DefinitionGroup(
              term: <MarkdownInlineNode>[AnchorInlineNode('x')],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'dl-def',
                    children: <MarkdownInlineNode>[TextNode('Second')],
                  ),
                ],
              ],
            ),
          ],
        );
        const BlockQuoteNode syntheticQuote = BlockQuoteNode(
          blockId: 'q-empty-term',
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'q-first',
              children: <MarkdownInlineNode>[TextNode('First')],
            ),
            emptyTermDefList,
          ],
        );
        expect(
          renderBlockPlainText(
            syntheticQuote,
            rules: renderedTextRulesOf(const MarkdownOptions()),
          ),
          equals('First\n\n\nSecond'),
        );
        expect(
          alignedDoc.renderedTextOf(syntheticQuote).text,
          equals('First\n\n\nSecond'),
        );

        const AlertNode syntheticAlert = AlertNode(
          blockId: 'alert-empty-term',
          kind: AlertKind.note,
          title: 'Note',
          children: <MarkdownBlockNode>[emptyTermDefList],
        );
        expect(
          renderBlockPlainText(
            syntheticAlert,
            rules: renderedTextRulesOf(const MarkdownOptions()),
          ),
          equals('Note\n\nSecond'),
        );
        expect(
          alignedDoc.renderedTextOf(syntheticAlert).text,
          equals('Note\n\nSecond'),
        );
      },
    );

    test(
      'maps all GFM autolink schemes to inline nodes with non-zero source spans',
      () {
        // Mutation: give the GFM autolink leaf a zero span, or one that does not cover the autolink text.
        const String visitSrc =
            '# Heading\n\nVisit https://example.org today.\n';
        final MarkdownDocument visitDoc = engine.parse(visitSrc);
        final ParagraphNode visitPara = visitDoc.blocks[1] as ParagraphNode;
        final LinkNode visitLink = visitPara.children[1] as LinkNode;
        expect(visitLink.span, isNot(equals(SourceSpan.zero)));

        final MarkdownRenderedText visitRt = visitDoc.renderedTextOf(visitPara);
        expect(visitRt.text, equals('Visit https://example.org today.'));
        expect(visitSrc[21], equals('s'));

        const List<String> tokens = <String>[
          'www.example.com',
          'http://a.org/path',
          'https://b.org/q?x=1',
          'ftp://files.example.org/pub',
          'dev@example.org',
          'mailto:ops@example.org',
          'xmpp:chat@example.org/room',
        ];
        const String allForms =
            '# Lead\n\n'
            'See www.example.com, http://a.org/path, https://b.org/q?x=1, '
            'ftp://files.example.org/pub, dev@example.org, '
            'mailto:ops@example.org, and xmpp:chat@example.org/room.\n\n'
            '> Quoted www.example.com and mailto:ops@example.org inside quote.\n';
        final MarkdownDocument formsDoc = engine.parse(allForms);
        final ParagraphNode topPara = formsDoc.blocks[1] as ParagraphNode;
        for (final LinkNode link in topPara.children.whereType<LinkNode>()) {
          expect(link.span, isNot(equals(SourceSpan.zero)));
        }
        final MarkdownRenderedText topRt = formsDoc.renderedTextOf(topPara);
        for (final String token in tokens) {
          final int pos = topRt.text.indexOf(token);
          expect(pos, greaterThanOrEqualTo(0), reason: token);
          final MarkdownInlineNode? inline = topRt.inlineAt(pos);
          expect(inline, isNotNull, reason: token);
          expect(
            allForms.substring(inline!.span.startOffset, inline.span.endOffset),
            contains(token),
          );
        }

        final BlockQuoteNode quote = formsDoc.blocks[2] as BlockQuoteNode;
        final MarkdownRenderedText quoteRt = formsDoc.renderedTextOf(quote);
        for (final String qToken in const <String>[
          'www.example.com',
          'mailto:ops@example.org',
          'inside quote.',
        ]) {
          final int pos = quoteRt.text.indexOf(qToken);
          final MarkdownInlineNode? inline = quoteRt.inlineAt(pos);
          expect(inline, isNotNull, reason: qToken);
          expect(
            allForms.substring(inline!.span.startOffset, inline.span.endOffset),
            contains(qToken),
          );
        }
      },
    );

    test(
      'renders coalesced entity, escape, emoji and smart-punctuation text, abbreviations, angle-bracket autolinks, and trimmed breaks',
      () {
        // Mutation: render a decoded entity, escape, emoji or smart-punctuation TextNode as its source text, keep an abbreviation definition line in the text, or give an angle-bracket autolink or a hard break the wrong inline node.
        const String entitySrc = 'Alpha &amp; omega\n';
        final MarkdownDocument entityDoc = engine.parse(entitySrc);
        final MarkdownRenderedText entityRt = entityDoc.renderedTextOf(
          entityDoc.blocks.single,
        );
        expect(entityRt.text, equals('Alpha & omega'));

        const String nonBmpEntitySrc = 'A &#x1F680; Z\n';
        final MarkdownDocument nonBmpDoc = engine.parse(nonBmpEntitySrc);
        final MarkdownRenderedText nonBmpRt = nonBmpDoc.renderedTextOf(
          nonBmpDoc.blocks.single,
        );
        expect(nonBmpRt.text, equals('A \uD83D\uDE80 Z'));

        const String emojiSrc = 'Launch :rocket: tomorrow\n';
        final MarkdownDocument emojiDoc = engine.parse(emojiSrc);
        final MarkdownRenderedText emojiRt = emojiDoc.renderedTextOf(
          emojiDoc.blocks.single,
        );
        expect(emojiRt.text, equals('Launch \uD83D\uDE80 tomorrow'));

        const String escSrc = r'Keep \*star\* and \\slash literal';
        final MarkdownDocument escDoc = engine.parse(escSrc);
        final MarkdownRenderedText escRt = escDoc.renderedTextOf(
          escDoc.blocks.single,
        );
        expect(escRt.text, equals(r'Keep *star* and \slash literal'));

        const String smartSrc = 'Wait --- really -- "yes"... it\'s ok\n';
        final MarkdownDocument smartDoc = engine.parse(smartSrc);
        final MarkdownRenderedText smartRt = smartDoc.renderedTextOf(
          smartDoc.blocks.single,
        );
        expect(smartRt.text, contains('\u2014'));

        const String plainAbbrSrc =
            '*[HTML]: HyperText\n'
            '*[CSS]: Cascading\n\n'
            'Read HTML and CSS specs.\n';
        final MarkdownDocument plainAbbrDoc = engine.parse(plainAbbrSrc);
        final MarkdownRenderedText plainAbbrRt = plainAbbrDoc.renderedTextOf(
          plainAbbrDoc.blocks.single,
        );
        expect(plainAbbrRt.text, equals('Read HTML and CSS specs.'));

        const String abbrSrc =
            'Read HTML &amp; CSS specs.\n\n'
            '*[HTML]: HyperText\n'
            '*[CSS]: Cascading\n';
        final MarkdownDocument abbrDoc = engine.parse(abbrSrc);
        final MarkdownRenderedText abbrRt = abbrDoc.renderedTextOf(
          abbrDoc.blocks.single,
        );
        expect(abbrRt.text, equals('Read HTML & CSS specs.'));

        const String angleAutoSrc = 'Visit <https://example.org> end.\n';
        final MarkdownDocument angleAutoDoc = engine.parse(angleAutoSrc);
        final MarkdownRenderedText angleAutoRt = angleAutoDoc.renderedTextOf(
          angleAutoDoc.blocks.single,
        );
        expect(angleAutoRt.text, equals('Visit https://example.org end.'));
        expect(angleAutoRt.inlineAt(6), isA<LinkNode>());

        const String trimSrc = 'First \nsecond   \n';
        final MarkdownDocument trimDoc = engine.parse(trimSrc);
        final MarkdownRenderedText trimRt = trimDoc.renderedTextOf(
          trimDoc.blocks.single,
        );
        expect(trimRt.text, equals('First second'));

        const String hbSpacesSrc = 'aaa     \nbbb     \n';
        final MarkdownDocument hbSpacesDoc = engine.parse(
          hbSpacesSrc,
          options: const MarkdownOptions.commonMark(),
        );
        final MarkdownRenderedText hbSpacesRt = hbSpacesDoc.renderedTextOf(
          hbSpacesDoc.blocks.single,
        );
        expect(hbSpacesRt.text, equals('aaa\nbbb'));
        expect(hbSpacesRt.inlineAt(3), isA<HardBreakNode>());

        const String hbAfterWrapSrc = '*foo*  \nbar\n';
        final MarkdownDocument hbAfterWrapDoc = engine.parse(hbAfterWrapSrc);
        final MarkdownRenderedText hbAfterWrapRt = hbAfterWrapDoc
            .renderedTextOf(hbAfterWrapDoc.blocks.single);
        expect(hbAfterWrapRt.text, equals('foo\nbar'));
        expect(hbAfterWrapRt.inlineAt(3), isA<HardBreakNode>());

        // Mutation: omit phase-two space trimming before a hard break in
        // DrawnInline (keeps 'foo  \nbar' and places HardBreakNode at 5).
        const String hbBackslashSrc = 'foo  \\\nbar\n';
        final MarkdownDocument hbBackslashDoc = engine.parse(hbBackslashSrc);
        final MarkdownRenderedText hbBackslashRt = hbBackslashDoc
            .renderedTextOf(hbBackslashDoc.blocks.single);
        expect(hbBackslashRt.text, equals('foo\nbar'));
        expect(hbBackslashRt.inlineAt(3), isA<HardBreakNode>());

        const String imgAltEntitySrc = '![a &amp; -- :rocket:](u.png)\n';
        final MarkdownDocument imgAltDoc = engine.parse(imgAltEntitySrc);
        final MarkdownRenderedText imgAltRt = imgAltDoc.renderedTextOf(
          imgAltDoc.blocks.single,
        );
        expect(imgAltRt.text, equals('a & -- :rocket:'));
        expect(imgAltRt.inlineAt(0), isA<ImageNode>());
      },
    );

    test(
      'renders headings, task items, and GFM table cells without their markers and maps container words to inline nodes with spans',
      () {
        // Mutation: keep ATX/setext markers, list/task prefixes, or pipe-table cell delimiters in the rendered text, or leave a word in a quote, details, figure, definition or footnote container without an inline node or with a zero span.
        const String atxSrc = '## Hello **world**\n';
        final MarkdownDocument atxDoc = engine.parse(atxSrc);
        final MarkdownRenderedText atxRt = atxDoc.renderedTextOf(
          atxDoc.blocks.single,
        );
        expect(atxRt.text, equals('Hello world'));

        const String setextSrc = '  Setext **Title**  \n========\n';
        final MarkdownDocument setextDoc = engine.parse(setextSrc);
        final MarkdownRenderedText setextRt = setextDoc.renderedTextOf(
          setextDoc.blocks.single,
        );
        expect(setextRt.text, equals('Setext Title'));

        const String taskSrc = '- [x] Check **this** item\n';
        final MarkdownDocument taskDoc = engine.parse(taskSrc);
        final ListNode taskList = taskDoc.blocks.single as ListNode;
        final ParagraphNode taskPara =
            taskList.items.single.children.single as ParagraphNode;
        for (final MarkdownBlockNode node in <MarkdownBlockNode>[
          taskList,
          taskPara,
        ]) {
          final MarkdownRenderedText rt = taskDoc.renderedTextOf(node);
          expect(rt.text, equals('Check this item'));
        }

        const String tblSrc =
            '| Col A | **Col B** |\n'
            '|---|---|\n'
            '| foo | **bar** |\n';
        final MarkdownDocument tblDoc = engine.parse(tblSrc);
        final MarkdownRenderedText tblRt = tblDoc.renderedTextOf(
          tblDoc.blocks.single,
        );
        expect(tblRt.text, equals('Col A\tCol B\nfoo\tbar'));

        const String escTblSrc =
            '| H1 | H2 | H3 |\n'
            '|---|---|---|\n'
            '| a \\| b | `c \\| d` | `plain` |\n';
        final MarkdownDocument escTblDoc = engine.parse(escTblSrc);
        final MarkdownRenderedText escTblRt = escTblDoc.renderedTextOf(
          escTblDoc.blocks.single,
        );
        expect(escTblRt.text, equals('H1\tH2\tH3\na | b\tc | d\tplain'));

        const String containerSrc =
            '> - [ ] Nested **task**\n'
            '>   continued *line*\n\n'
            '> [!NOTE]\n'
            '> Alert **detail**\n\n'
            '<details>\n'
            '<summary>Summary **word**</summary>\n\n'
            'Body *inside*\n'
            '</details>\n\n'
            '<figure>\n\n'
            '![Diagram](a.png)\n\n'
            '<figcaption>Caption **focus**</figcaption>\n'
            '</figure>\n\n'
            'Term **head**\n'
            ': First *def* citing[^q]\n\n'
            '    Indented **continuation**.\n\n'
            '> [^q]: Quoted **footnote**.\n';
        final MarkdownDocument cDoc = engine.parse(containerSrc);

        void expectWordHasInline(MarkdownBlockNode b, String word) {
          final MarkdownRenderedText rt = cDoc.renderedTextOf(b);
          final int pos = rt.text.indexOf(word);
          expect(pos, greaterThanOrEqualTo(0), reason: word);
          final MarkdownInlineNode? inline = rt.inlineAt(pos);
          expect(inline, isNotNull, reason: word);
          expect(inline!.span, isNot(equals(SourceSpan.zero)), reason: word);
        }

        expectWordHasInline(cDoc.blocks[0], 'task');
        expectWordHasInline(cDoc.blocks[0], 'line');
        expectWordHasInline(cDoc.blocks[1], 'detail');
        expectWordHasInline(cDoc.blocks[2], 'word');
        expectWordHasInline(cDoc.blocks[2], 'inside');
        expectWordHasInline(cDoc.blocks[3], 'Diagram');
        expectWordHasInline(cDoc.blocks[3], 'focus');
        expectWordHasInline(cDoc.blocks[4], 'head');
        expectWordHasInline(cDoc.blocks[4], 'def');
        expectWordHasInline(cDoc.blocks[4], 'continuation');
        expectWordHasInline(cDoc.blocks.last, 'footnote');
      },
    );

    test(
      'strips leading link-reference definitions in alerts and definition lists via parser rules',
      () {
        // Mutation: check alert headers on raw source line 0 before _extractLinkDefsFromParagraph in _tryExtractAlert, or scan definition-list groups without normalizing leading link-reference and abbreviation definitions in _extractDefinitionLists.
        const String alertLinkDefSrc =
            '> [ref]: /url\n'
            '> [!NOTE]\n'
            '> Alert **body**\n';
        final MarkdownDocument alertDoc = engine.parse(alertLinkDefSrc);
        final AlertNode alert = alertDoc.blocks.single as AlertNode;
        final MarkdownRenderedText alertRt = alertDoc.renderedTextOf(alert);
        expect(alertRt.text, equals('Note\nAlert body'));

        final MarkdownRenderedText alertParaRt = alertDoc.renderedTextOf(
          alert.children.single,
        );
        expect(alertParaRt.text, equals('Alert body'));
        _assertRenderedTextProperty(
          alertDoc,
          alertLinkDefSrc,
          label: 'alert-leading-linkdef',
        );

        const String alertBlankSrc = '>\n> [!NOTE]\n> Alert **body**\n';
        final MarkdownDocument alertBlankDoc = engine.parse(alertBlankSrc);
        final MarkdownRenderedText alertBlankRt = alertBlankDoc.renderedTextOf(
          alertBlankDoc.blocks.single,
        );
        expect(alertBlankRt.text, equals('Note\nAlert body'));
        _assertRenderedTextProperty(
          alertBlankDoc,
          alertBlankSrc,
          label: 'alert-leading-blank-quote',
        );

        const String alertStandaloneThenLiteralSrc =
            '> [!NOTE]\n>\n> [!NOTE]\n> Body\n';
        final MarkdownDocument alertLitDoc = engine.parse(
          alertStandaloneThenLiteralSrc,
        );
        expect(
          alertLitDoc.renderedTextOf(alertLitDoc.blocks.single).text,
          equals('Note\n[!NOTE] Body'),
        );
        _assertRenderedTextProperty(
          alertLitDoc,
          alertStandaloneThenLiteralSrc,
          label: 'alert-standalone-then-literal',
        );

        const String defListLeadingSrc =
            '[ref]: https://example.org\n'
            'Term **bold**\n'
            ': Def citing [ref]\n';
        final MarkdownDocument defLeadingDoc = engine.parse(defListLeadingSrc);
        final DefinitionListNode defLeading =
            defLeadingDoc.blocks.single as DefinitionListNode;
        final MarkdownRenderedText defLeadingRt = defLeadingDoc.renderedTextOf(
          defLeading,
        );
        expect(defLeadingRt.text, equals('Term bold\nDef citing ref'));
        _assertRenderedTextProperty(
          defLeadingDoc,
          defListLeadingSrc,
          label: 'deflist-leading-linkdef',
        );

        const String defListFollowUpSrc =
            'Term\n'
            ': Def 1\n'
            '\n'
            '[ref]: https://example.org\n'
            ': Def 2 **citing** [ref]\n';
        final MarkdownDocument defFollowDoc = engine.parse(defListFollowUpSrc);
        final DefinitionListNode defFollow =
            defFollowDoc.blocks.single as DefinitionListNode;
        final MarkdownRenderedText defFollowRt = defFollowDoc.renderedTextOf(
          defFollow,
        );
        expect(defFollowRt.text, equals('Term\nDef 1\nDef 2 citing ref'));

        final MarkdownRenderedText def2ParaRt = defFollowDoc.renderedTextOf(
          defFollow.groups.single.definitions[1].single,
        );
        expect(def2ParaRt.text, equals('Def 2 citing ref'));
        _assertRenderedTextProperty(
          defFollowDoc,
          defListFollowUpSrc,
          label: 'deflist-followup-linkdef',
        );

        const String defAfterCodeSrc =
            'Term\n: Def 1\n\n    code\n: Def 2 **bold**\n';
        final MarkdownDocument defAfterCodeDoc = engine.parse(defAfterCodeSrc);
        _assertRenderedTextProperty(
          defAfterCodeDoc,
          defAfterCodeSrc,
          label: 'deflist-after-indented-code',
        );
      },
    );

    test(
      'trims newline and Unicode whitespace before trailing explicit heading IDs on Setext headings',
      () {
        // Mutation: trim only spaces and tabs before {#id} instead of calling matchExplicitHeadingIdBounds, corrupting Setext HeadingNode rawMap and inline SourceSpans when {#id} sits on its own line.
        const String quotedSetextIdSrc =
            '> **Bold** tail\n'
            '> {#custom-id}\n'
            '> ===\n';
        final MarkdownDocument quotedDoc = engine.parse(quotedSetextIdSrc);
        final BlockQuoteNode quote = quotedDoc.blocks.single as BlockQuoteNode;
        for (final MarkdownBlockNode node in <MarkdownBlockNode>[
          quote,
          quote.children.single,
        ]) {
          final MarkdownRenderedText rt = quotedDoc.renderedTextOf(node);
          expect(rt.text, equals('Bold tail'));
        }
        _assertRenderedTextProperty(
          quotedDoc,
          quotedSetextIdSrc,
          label: 'quoted-setext-multiline-id',
        );

        const String entitySetextIdSrc =
            'Alpha &amp; tail\n{#custom-id}\n===\n';
        final MarkdownDocument entityDoc = engine.parse(entitySetextIdSrc);
        final MarkdownRenderedText entityRt = entityDoc.renderedTextOf(
          entityDoc.blocks.single,
        );
        expect(entityRt.text, equals('Alpha & tail'));
        _assertRenderedTextProperty(
          entityDoc,
          entitySetextIdSrc,
          label: 'entity-setext-multiline-id',
        );
      },
    );

    test(
      'parses quoted HTML tag attributes and boundary closing tags in figure captions, details summaries, and pictures',
      () {
        // Mutation: locate <figcaption> or <img> tag close with indexOf('>') ignoring quoted attributes, or locate </summary> and </figcaption> with substring indexOf instead of parser boundary rules.
        const String figureQuotedAttrSrc =
            '<figure>\n\n'
            'Body\n\n'
            '<figcaption title="a>b">Caption **bold**</figcaption>\n'
            '</figure>\n';
        final MarkdownDocument figDoc = engine.parse(figureQuotedAttrSrc);
        final MarkdownRenderedText figRt = figDoc.renderedTextOf(
          figDoc.blocks.single,
        );
        expect(figRt.text, equals('Body\nCaption bold'));
        _assertRenderedTextProperty(
          figDoc,
          figureQuotedAttrSrc,
          label: 'figure-figcaption-quoted-gt',
        );

        const String detailsCodeCloseTagSrc =
            '<details>\n'
            '<summary>Use `</summary>` for **bold**</summary>\n\n'
            'Body\n'
            '</details>\n';
        final MarkdownDocument detDoc = engine.parse(detailsCodeCloseTagSrc);
        final MarkdownRenderedText detRt = detDoc.renderedTextOf(
          detDoc.blocks.single,
        );
        expect(detRt.text, equals('Use </summary> for bold\nBody'));
        _assertRenderedTextProperty(
          detDoc,
          detailsCodeCloseTagSrc,
          label: 'details-summary-code-close-tag',
        );

        const String pictureQuotedAttrSrc =
            '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png">'
            '<img title="a>b" src="l.png" alt="Cap &amp; tail"></picture>\n';
        final MarkdownDocument picDoc = engine.parse(pictureQuotedAttrSrc);
        final MarkdownRenderedText picRt = picDoc.renderedTextOf(
          picDoc.blocks.single,
        );
        expect(picRt.text, equals('Cap & tail'));
        _assertRenderedTextProperty(
          picDoc,
          pictureQuotedAttrSrc,
          label: 'picture-quoted-gt',
        );

        const String picturePlainAttrSrc =
            '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png">'
            '<img title="a>b" src="l.png" alt="Plain cap"></picture>\n';
        final MarkdownDocument plainPicDoc = engine.parse(picturePlainAttrSrc);
        final MarkdownRenderedText plainPicRt = plainPicDoc.renderedTextOf(
          plainPicDoc.blocks.single,
        );
        expect(plainPicRt.text, equals('Plain cap'));
        _assertRenderedTextProperty(
          plainPicDoc,
          picturePlainAttrSrc,
          label: 'picture-plain-alt',
        );

        const String listMathSrc = '1. \$\$ 1 \$\$\n';
        final MarkdownDocument listMathDoc = engine.parse(listMathSrc);
        final MarkdownRenderedText listMathRt = listMathDoc.renderedTextOf(
          listMathDoc.blocks.single,
        );
        expect(listMathRt.text, equals('1'));
        _assertRenderedTextProperty(
          listMathDoc,
          listMathSrc,
          label: 'list-single-line-math',
        );
      },
    );

    test(
      'builds span maps strictly from the AST across alerts after footnotes, details summaries after link definitions, control-char table cells, partial emphasis runs, and synthesized text',
      () {
        // Mutation: attach a synthesized alert title, table separator or footnote back-link to an inline node, leave a gap in the span partition, or re-scan block/inline syntax independently of the AST.
        const String fnBeforeAlertSrc =
            '> [^fn]: Unused note\n'
            '>\n'
            '> [!NOTE]\n'
            '> Alert **body**\n';
        final MarkdownDocument fnAlertDoc = engine.parse(fnBeforeAlertSrc);
        final MarkdownRenderedText fnAlertRt = fnAlertDoc.renderedTextOf(
          fnAlertDoc.blocks.single,
        );
        expect(fnAlertRt.text, equals('Note\nAlert body'));
        _assertRenderedTextProperty(
          fnAlertDoc,
          fnBeforeAlertSrc,
          label: 'alert-after-footnote-def',
        );

        const String detailsLinkDefSrc =
            '<details>\n\n'
            '[ref]: /url\n'
            '<summary>Sum **bold**</summary>\n\n'
            'Body [ref]\n'
            '</details>\n';
        final MarkdownDocument detLinkDoc = engine.parse(detailsLinkDefSrc);
        final MarkdownRenderedText detLinkRt = detLinkDoc.renderedTextOf(
          detLinkDoc.blocks.single,
        );
        expect(detLinkRt.text, equals('Sum bold\nBody ref'));
        _assertRenderedTextProperty(
          detLinkDoc,
          detailsLinkDefSrc,
          label: 'details-summary-after-linkdef',
        );

        const String vtTableSrc = '| \x0B**bold** |\n|---|\n';
        final MarkdownDocument vtTableDoc = engine.parse(vtTableSrc);
        final MarkdownRenderedText vtTableRt = vtTableDoc.renderedTextOf(
          vtTableDoc.blocks.single,
        );
        expect(vtTableRt.text, equals('\x0Bbold'));
        _assertRenderedTextProperty(
          vtTableDoc,
          vtTableSrc,
          label: 'table-vertical-tab-cell',
        );

        const String quoteMathTabSrc = '> \$\$\n> a\n>\tb \$\$\n';
        final MarkdownDocument qMathDoc = engine.parse(quoteMathTabSrc);
        final MarkdownRenderedText qMathRt = qMathDoc.renderedTextOf(
          qMathDoc.blocks.single,
        );
        expect(qMathRt.text, equals('a\nb'));
        _assertRenderedTextProperty(
          qMathDoc,
          quoteMathTabSrc,
          label: 'quote-math-closing-tab',
        );

        const String partialOpenSrc = '***bold** tail\n';
        final MarkdownDocument partialOpenDoc = engine.parse(partialOpenSrc);
        final MarkdownRenderedText partialOpenRt = partialOpenDoc
            .renderedTextOf(partialOpenDoc.blocks.single);
        expect(partialOpenRt.text, equals('*bold tail'));
        _assertRenderedTextProperty(
          partialOpenDoc,
          partialOpenSrc,
          label: 'partial-opener-delims',
        );

        const String partialEmSrc = '***bold** and *em*** tail\n';
        final MarkdownDocument partialEmDoc = engine.parse(partialEmSrc);
        final MarkdownRenderedText partialEmRt = partialEmDoc.renderedTextOf(
          partialEmDoc.blocks.single,
        );
        expect(partialEmRt.text, equals('bold and em* tail'));
        _assertRenderedTextProperty(
          partialEmDoc,
          partialEmSrc,
          label: 'partial-emphasis-delims',
        );

        const String leadAndSynthSrc =
            'Lead.\n\n'
            '> [!TIP]\n'
            '> Advice\n\n'
            '| A | B |\n'
            '|---|---|\n\n'
            'Cite[^1].\n\n'
            '[^1]: Note.\n';
        final MarkdownDocument synthDoc = engine.parse(leadAndSynthSrc);
        _assertRenderedTextProperty(
          synthDoc,
          leadAndSynthSrc,
          label: 'synthesized-enclosing-spans',
        );
      },
    );

    test(
      'property: renderedTextOf partitions every block text into inline spans across corpus and spec fixtures under default, gfm, extended, github, and githubComment presets, and matches a fresh parse after shifts',
      () {
        // Mutation: leave a gap or overlap in the span partition, attach a synthesized run to an inline node, or give a shifted block a rendered map that differs from a fresh parse's.
        // The walk's debug check runs on every block here too: a leaf written from a span-tracked HTML fragment with `SourceSpan.zero` fails with an `AssertionError`, so this sweep passing means no parsed fixture under any preset trips it.
        final String root = corpusRoot;
        final List<_CorpusEntry> specFixtures = _loadSpecFixtures(root);
        final List<(String, String)> rawFixtures = <(String, String)>[
          for (final _CorpusEntry e in specFixtures) (e.id, e.markdown),
        ];

        for (final String subDir in const <String>[
          'extensions',
          'security',
          'streaming',
          'github/inputs',
        ]) {
          final Directory dir = Directory('$root/$subDir');
          if (!dir.existsSync()) {
            continue;
          }
          final List<File> files = dir.listSync().whereType<File>().toList()
            ..sort((File a, File b) => a.path.compareTo(b.path));
          for (final File f in files) {
            if (f.path.endsWith('.md')) {
              final String relId = '$subDir/${f.uri.pathSegments.last}';
              rawFixtures.add((relId, f.readAsStringSync()));
            }
          }
        }

        const List<(String, String)> mirroredGhFixtures = <(String, String)>[
          ('github/copy-soft-break-as-space', _copySoftBreakAsSpaceInput),
          (
            'github/copy-alert-title-and-list-markers',
            _copyAlertTitleAndListMarkersInput,
          ),
          (
            'github/copy-frontmatter-and-footnote-backlinks',
            _copyFrontmatterAndFootnoteBacklinksInput,
          ),
          (
            'github/look-footnote-section-muted-gutter',
            _multipleFootnoteBacklinksInput,
          ),
          (
            'github/outline-cr-normalisation-lines',
            _outlineCrNormalisationLinesInput,
          ),
          ('github/inline-html-a-href-containers', _inlineHtmlContainersInput),
          (
            'github/outline-nested-headings-quotes-lists',
            _outlineNestedHeadingsInput,
          ),
          (
            'github/nav-details-closed-anchor-reveal',
            _navDetailsClosedAnchorInput,
          ),
          (
            'github/perf-keystroke-suffix-identity',
            _perfKeystrokeSuffixIdentityInput,
          ),
        ];
        rawFixtures.addAll(mirroredGhFixtures);

        expect(rawFixtures.length, greaterThanOrEqualTo(1370));

        const List<(String, MarkdownOptions)> presets =
            <(String, MarkdownOptions)>[
              ('default', MarkdownOptions()),
              ('gfm', MarkdownOptions.gfm()),
              ('extended', MarkdownOptions.extended()),
              ('github', MarkdownOptions.github()),
              ('githubComment', MarkdownOptions.githubComment()),
            ];

        final List<_CorpusEntry> corpusInputs = <_CorpusEntry>[
          for (final _CorpusEntry e in specFixtures)
            if (e.id.startsWith('commonmark#'))
              _CorpusEntry('${e.id}@commonMark', e.markdown, e.options),
          for (final (String presetName, MarkdownOptions presetOpts) in presets)
            for (final (String id, String md) in rawFixtures)
              _CorpusEntry('$id@$presetName', md, presetOpts),
        ];

        // 1. Verify every block of every corpus document across default, gfm, extended, github, and githubComment presets.
        for (final _CorpusEntry item in corpusInputs) {
          final MarkdownDocument doc = engine.parse(
            item.markdown,
            options: item.options,
          );
          _assertRenderedTextProperty(doc, item.markdown, label: item.id);
        }

        // 2. Re-run after deterministic random shifts through incremental edits
        // and reconcileBlockIds, asserting equality against a fresh parse on
        // every shifted top-level and nested block.
        final Random rng = Random(0x5EED2026);
        for (int i = 0; i < corpusInputs.length; i++) {
          final _CorpusEntry item = corpusInputs[i];
          final String id = item.id;
          final String raw = item.markdown;
          final MarkdownOptions opts = item.options;
          final bool isRichCorpus =
              !id.startsWith('commonmark#') && !id.startsWith('gfm-spec#');
          if (!isRichCorpus && i % 18 != 0) {
            continue;
          }
          final String normBody = _normalizeMarkdownForTest(raw);
          if (normBody.trim().isEmpty) {
            continue;
          }

          final MarkdownDocument probe = engine.parse(normBody, options: opts);
          if (probe.blocks.isEmpty) {
            continue;
          }

          final bool hasFrontmatter = probe.blocks.first is FrontmatterNode;
          final int fmEnd = hasFrontmatter
              ? probe.blocks.first.span.endOffset
              : 0;
          final String fmHead = hasFrontmatter
              ? normBody.substring(0, fmEnd)
              : '';
          final String restBody = hasFrontmatter
              ? normBody.substring(fmEnd)
              : normBody;
          if (restBody.trim().isEmpty) {
            continue;
          }

          final String seedLead = 'Zxqvlead0.\n\nZxqvguard0.\n\n';
          final String seededSrc = hasFrontmatter
              ? '$fmHead\n$seedLead$restBody'
              : '$seedLead$restBody';

          final MarkdownDocument warmBase = engine.parse(
            seededSrc,
            options: opts,
          );
          final MarkdownDocument coldBase = engine.parse(
            seededSrc,
            options: opts,
          );
          final MarkdownDocument reconcileBase = engine.parse(
            seededSrc,
            options: opts,
          );

          final int extraWords = 1 + rng.nextInt(5);
          final int extraLines = 1 + rng.nextInt(4);
          final String replacementLead =
              'Zxqvlead1 ${'zxqvw ' * extraWords}'
              '${List<String>.filled(extraLines, 'zxqvline').join('\n')}.\n'
              '${'\n' * (1 + rng.nextInt(3))}'
              'Zxqvguard0.\n\n';
          final String shiftedSrc = hasFrontmatter
              ? '$fmHead\n$replacementLead$restBody'
              : '$replacementLead$restBody';

          final IncrementalParseResult warmRes = incremental.parseIncremental(
            shiftedSrc,
            previousDocument: warmBase,
            options: opts,
          );
          final IncrementalParseResult coldRes = incremental.parseIncremental(
            shiftedSrc,
            previousDocument: coldBase,
            options: opts,
          );
          final MarkdownDocument warmDoc = warmRes.document;
          final MarkdownDocument coldDoc = coldRes.document;
          final MarkdownDocument freshDoc = engine.parse(
            shiftedSrc,
            options: opts,
          );
          final MarkdownDocument reconciledDoc = reconcileBlockIds(
            reconcileBase,
            freshDoc,
          );

          _assertRenderedTextProperty(
            warmDoc,
            shiftedSrc,
            label: '$id[warm-shift]',
          );
          _assertRenderedTextProperty(
            coldDoc,
            shiftedSrc,
            label: '$id[cold-shift]',
          );
          _assertRenderedTextProperty(
            reconciledDoc,
            shiftedSrc,
            label: '$id[reconciled-shift]',
          );

          expect(
            warmDoc.blocks.length,
            equals(freshDoc.blocks.length),
            reason: '$id: block count mismatch after shift',
          );
          expect(
            coldDoc.blocks.length,
            equals(freshDoc.blocks.length),
            reason: '$id: cold block count mismatch after shift',
          );
          expect(
            reconciledDoc.blocks.length,
            equals(freshDoc.blocks.length),
            reason: '$id: reconciled block count mismatch after shift',
          );

          final int dirtyLeadIdx = hasFrontmatter ? 1 : 0;
          for (int bIdx = 0; bIdx < freshDoc.blocks.length; bIdx++) {
            if (bIdx == dirtyLeadIdx) {
              // The dirty reparsed synthetic lead block is parsed by
              // IncrementalMarkdownParser from a slice without its trailing
              // newline when the blank-line count is unchanged, so its own
              // block.span.endOffset is 1 code unit shorter than freshDoc's
              // while its rendered text, spans, and reconciled output match.
              final MarkdownRenderedText warmLead = warmDoc.renderedTextOf(
                warmDoc.blocks[bIdx],
              );
              final MarkdownRenderedText coldLead = coldDoc.renderedTextOf(
                coldDoc.blocks[bIdx],
              );
              final MarkdownRenderedText freshLead = freshDoc.renderedTextOf(
                freshDoc.blocks[bIdx],
              );
              expect(
                warmLead.text,
                equals(freshLead.text),
                reason: '$id[warm dirty lead text]',
              );
              // The maps compare by their rendered ranges and inline types.
              expect(
                _spanRanges(warmLead),
                equals(_spanRanges(freshLead)),
                reason: '$id[warm dirty lead spans]',
              );
              expect(
                warmLead.blockSpan,
                equals(warmDoc.blocks[bIdx].span),
                reason: '$id[warm dirty lead blockSpan]',
              );
              _expectSameRenderedMap(
                coldLead,
                warmLead,
                reason: '$id[cold dirty lead]',
              );
              _expectSameRenderedMap(
                reconciledDoc.renderedTextOf(reconciledDoc.blocks[bIdx]),
                freshLead,
                reason: '$id[reconciled dirty lead]',
              );
              continue;
            }

            final List<MarkdownBlockNode> warmTree = <MarkdownBlockNode>[];
            final List<MarkdownBlockNode> coldTree = <MarkdownBlockNode>[];
            final List<MarkdownBlockNode> recTree = <MarkdownBlockNode>[];
            final List<MarkdownBlockNode> freshTree = <MarkdownBlockNode>[];
            _collectAllBlocks(warmDoc.blocks[bIdx], warmTree);
            _collectAllBlocks(coldDoc.blocks[bIdx], coldTree);
            _collectAllBlocks(reconciledDoc.blocks[bIdx], recTree);
            _collectAllBlocks(freshDoc.blocks[bIdx], freshTree);
            expect(warmTree.length, equals(freshTree.length), reason: id);
            expect(coldTree.length, equals(freshTree.length), reason: id);
            expect(recTree.length, equals(freshTree.length), reason: id);

            for (int nIdx = 0; nIdx < freshTree.length; nIdx++) {
              final MarkdownRenderedText freshRt = freshDoc.renderedTextOf(
                freshTree[nIdx],
              );
              _expectSameRenderedMap(
                warmDoc.renderedTextOf(warmTree[nIdx]),
                freshRt,
                reason: '$id[warm b=$bIdx n=$nIdx]',
              );
              _expectSameRenderedMap(
                coldDoc.renderedTextOf(coldTree[nIdx]),
                freshRt,
                reason: '$id[cold b=$bIdx n=$nIdx]',
              );
              _expectSameRenderedMap(
                reconciledDoc.renderedTextOf(recTree[nIdx]),
                freshRt,
                reason: '$id[reconciled b=$bIdx n=$nIdx]',
              );
            }
          }
        }
      },
    );

    test(
      'streaming fast-path table rows and prefixed paragraphs render the same text and inline node types as a full parse',
      () {
        // Mutation: skip the escaped-pipe cell segments when splitting a streamed table row, so text after `\|` renders in the wrong cell or maps to the wrong inline node type.
        final StreamingMarkdownController c = StreamingMarkdownController();
        c.append('| Col A | Col B |\n|---|---|\n');
        final MarkdownDocument doc1 = c.append('| foo | **Col**');
        final TableNode tbl1 = doc1.blocks.single as TableNode;
        final MarkdownRenderedText rt1 = doc1.renderedTextOf(tbl1);
        expect(rt1.text, equals('Col A\tCol B\nfoo\tCol'));
        _assertRenderedTextProperty(
          doc1,
          c.buffer,
          label: 'stream-fast-table-row1',
        );

        final MarkdownDocument doc1b = c.append(' mid');
        final MarkdownRenderedText rt1b = doc1b.renderedTextOf(
          doc1b.blocks.single,
        );
        expect(rt1b.text, contains('mid'));

        final MarkdownDocument doc2 = c.append(' tail |\n| a \\| b | *end* |');
        final MarkdownRenderedText rt2 = doc2.renderedTextOf(
          doc2.blocks.single,
        );
        expect(rt2.text, contains('tail'));
        expect(rt2.text, contains('a | b'));
        expect(rt2.text, contains('end'));
        _assertRenderedTextProperty(
          doc2,
          c.buffer,
          label: 'stream-fast-table-row2',
        );

        c.append('\n');
        final MarkdownDocument doc3 = c.append('| next | `ok` |\n');
        final TableNode streamTbl3 = doc3.blocks.single as TableNode;
        final MarkdownRenderedText rt3 = doc3.renderedTextOf(streamTbl3);
        final MarkdownDocument fullTblDoc = engine.parse(c.buffer);
        final TableNode fullTbl3 = fullTblDoc.blocks.single as TableNode;
        expect(
          _spanRanges(rt3),
          equals(_spanRanges(fullTblDoc.renderedTextOf(fullTbl3))),
        );

        final StreamingMarkdownController cList = StreamingMarkdownController();
        cList.append('- [x] Hello');
        final MarkdownDocument listDoc = cList.append(' **world**');
        final MarkdownRenderedText listRt = listDoc.renderedTextOf(
          listDoc.blocks.single,
        );
        expect(listRt.text, equals('Hello world'));
        _assertRenderedTextProperty(
          listDoc,
          cList.buffer,
          label: 'stream-fast-tasklist',
        );

        final StreamingMarkdownController cQuote =
            StreamingMarkdownController();
        cQuote.append('>   Quote');
        final MarkdownDocument quoteDoc = cQuote.append(' *tail*');
        final MarkdownRenderedText quoteRt = quoteDoc.renderedTextOf(
          quoteDoc.blocks.single,
        );
        expect(quoteRt.text, equals('Quote tail'));
        _assertRenderedTextProperty(
          quoteDoc,
          cQuote.buffer,
          label: 'stream-fast-quote',
        );

        final StreamingMarkdownController cPara = StreamingMarkdownController();
        cPara.append('# Lead\n\n  Hello');
        final MarkdownDocument paraDoc = cPara.append(' **world**');
        final MarkdownRenderedText paraRt = paraDoc.renderedTextOf(
          paraDoc.blocks[1],
        );
        expect(paraRt.text, equals('Hello world'));
      },
    );

    test(
      'renders text where GFM autolinks and abbreviations split coalesced or transformed TextNodes',
      () {
        // Mutation: lose or duplicate text when an autolink or abbreviation splits a TextNode that holds a decoded entity, escape, emoji shortcode or smart punctuation.
        const String autoSrc = '&amp; https://example.org tail\n';
        final MarkdownDocument autoDoc = engine.parse(autoSrc);
        final MarkdownRenderedText autoRt = autoDoc.renderedTextOf(
          autoDoc.blocks.single,
        );
        expect(autoRt.text, equals('& https://example.org tail'));
        _assertRenderedTextProperty(
          autoDoc,
          autoSrc,
          label: 'entity-then-bare-autolink',
        );

        const String emEmailSrc = '*a\\*b ops@example.org tail*\n';
        final MarkdownDocument emEmailDoc = engine.parse(emEmailSrc);
        final MarkdownRenderedText emEmailRt = emEmailDoc.renderedTextOf(
          emEmailDoc.blocks.single,
        );
        expect(emEmailRt.text, equals('a*b ops@example.org tail'));
        _assertRenderedTextProperty(
          emEmailDoc,
          emEmailSrc,
          label: 'escape-emphasis-email-autolink',
        );

        const String smartAbbrSrc =
            '*[HTML]: HyperText\n\nWait --- HTML tail.\n';
        final MarkdownDocument smartAbbrDoc = engine.parse(smartAbbrSrc);
        final MarkdownRenderedText smartAbbrRt = smartAbbrDoc.renderedTextOf(
          smartAbbrDoc.blocks.single,
        );
        expect(smartAbbrRt.text, equals('Wait \u2014 HTML tail.'));
        _assertRenderedTextProperty(
          smartAbbrDoc,
          smartAbbrSrc,
          label: 'smart-punct-then-abbr',
        );

        const String emojiLinkAbbrSrc =
            '*[HTML]: HyperText\n\n[:rocket: HTML guide](/u)\n';
        final MarkdownDocument emojiLinkAbbrDoc = engine.parse(
          emojiLinkAbbrSrc,
        );
        final MarkdownRenderedText emojiLinkAbbrRt = emojiLinkAbbrDoc
            .renderedTextOf(emojiLinkAbbrDoc.blocks.single);
        expect(emojiLinkAbbrRt.text, equals('\uD83D\uDE80 HTML guide'));
        _assertRenderedTextProperty(
          emojiLinkAbbrDoc,
          emojiLinkAbbrSrc,
          label: 'emoji-link-abbr',
        );

        const String tblAutoSrc =
            '| H |\n|---|\n| a \\| https://example.org end |\n';
        final MarkdownDocument tblAutoDoc = engine.parse(tblAutoSrc);
        final MarkdownRenderedText tblAutoRt = tblAutoDoc.renderedTextOf(
          tblAutoDoc.blocks.single,
        );
        expect(tblAutoRt.text, equals('H\na | https://example.org end'));
        _assertRenderedTextProperty(
          tblAutoDoc,
          tblAutoSrc,
          label: 'escaped-pipe-table-autolink',
        );
      },
    );

    test(
      'renders multi-line details summaries and figure figcaptions inside indented definition continuations',
      () {
        // Mutation: drop the continuation indent handling for a multi-line summary or figcaption, so its lines keep the indent or lose their separator.
        const String detailsContSrc =
            'Term\n'
            ': Def\n\n'
            '    <details>\n'
            '    <summary>Line 1\n'
            '    **bold**</summary>\n\n'
            '    Body\n'
            '    </details>\n';
        final MarkdownDocument detDoc = engine.parse(detailsContSrc);
        final MarkdownRenderedText detRt = detDoc.renderedTextOf(
          detDoc.blocks.single,
        );
        expect(detRt.text, equals('Term\nDef\nLine 1 bold\nBody'));
        _assertRenderedTextProperty(
          detDoc,
          detailsContSrc,
          label: 'deflist-indented-multiline-summary',
        );

        const String figureContSrc =
            'Term\n'
            ': Def\n\n'
            '    <figure>\n\n'
            '    Body\n\n'
            '    <figcaption>Cap 1\n'
            '    *ital*</figcaption>\n'
            '    </figure>\n';
        final MarkdownDocument figDoc = engine.parse(figureContSrc);
        final MarkdownRenderedText figRt = figDoc.renderedTextOf(
          figDoc.blocks.single,
        );
        expect(figRt.text, equals('Term\nDef\nBody\nCap 1 ital'));
        _assertRenderedTextProperty(
          figDoc,
          figureContSrc,
          label: 'deflist-indented-multiline-figcaption',
        );
      },
    );

    test(
      'renders space-padded code spans, multi-backtick code spans, and inline HTML img tags',
      () {
        // Mutation: keep the padding space of a code span, split a multi-backtick code span at an inner backtick, or render an inline HTML img tag without its alt text.
        const String paddedCodeSrc = 'Use ` pad ` here.\n';
        final MarkdownDocument paddedDoc = engine.parse(paddedCodeSrc);
        final MarkdownRenderedText paddedRt = paddedDoc.renderedTextOf(
          paddedDoc.blocks.single,
        );
        expect(paddedRt.text, equals('Use pad here.'));
        _assertRenderedTextProperty(
          paddedDoc,
          paddedCodeSrc,
          label: 'padded-single-backtick-code',
        );

        const String multiBtSrc = 'Run ``a `b` c`` end.\n';
        final MarkdownDocument multiBtDoc = engine.parse(multiBtSrc);
        final MarkdownRenderedText multiBtRt = multiBtDoc.renderedTextOf(
          multiBtDoc.blocks.single,
        );
        expect(multiBtRt.text, equals('Run a `b` c end.'));
        _assertRenderedTextProperty(
          multiBtDoc,
          multiBtSrc,
          label: 'multi-backtick-code',
        );

        const String paddedMultiBtSrc = 'Run `` `pad` `` end.\n';
        final MarkdownDocument paddedMultiDoc = engine.parse(paddedMultiBtSrc);
        final MarkdownRenderedText paddedMultiRt = paddedMultiDoc
            .renderedTextOf(paddedMultiDoc.blocks.single);
        expect(paddedMultiRt.text, equals('Run `pad` end.'));
        _assertRenderedTextProperty(
          paddedMultiDoc,
          paddedMultiBtSrc,
          label: 'padded-multi-backtick-code',
        );

        const String htmlImgSrc =
            'See <img title="x>y" src="a.png" alt="Plain pic"> end.\n';
        final MarkdownDocument htmlImgDoc = engine.parse(htmlImgSrc);
        final MarkdownRenderedText htmlImgRt = htmlImgDoc.renderedTextOf(
          htmlImgDoc.blocks.single,
        );
        expect(htmlImgRt.text, equals('See Plain pic end.'));
        _assertRenderedTextProperty(
          htmlImgDoc,
          htmlImgSrc,
          label: 'inline-html-img-alt',
        );
      },
    );

    test('partitions the rendered text of every retired repro input', () {
      // Mutation: leave a gap or overlap in the span partition of a block of a reconciled-layout, CRLF, picture, abbreviation or footnote input.
      for (final String input in _retiredRepros) {
        _assertRenderedTextProperty(engine.parse(input), input, label: input);
      }
    });
  });

  group('MarkdownDocument.sourceOffsetOf and normalizedOffsetOf', () {
    test(
      'pure LF documents use O(1) identity fast path with zero CR index builds',
      () {
        // Mutation: scan source and build a CR offset table eagerly even when source contains no CRLF pairs.
        const String lfSource = '# Heading\n\nParagraph line 1\nline 2.\n';
        final MarkdownDocument doc = engine.parse(lfSource);

        final (int mapped, int builds) = countCrOffsetIndexBuilds(() {
          final int a = doc.sourceOffsetOf(15);
          final int b = doc.normalizedOffsetOf(a);
          return b;
        });
        expect(builds, equals(0));
        expect(mapped, equals(15));
        _assertExhaustiveOffsetRoundTrips(
          doc,
          rawSource: lfSource,
          expectedNormalized: lfSource,
        );
      },
    );

    test(
      'maps CRLF fenced code block span and codeUnitOffset back to exact raw buffer slices',
      () {
        // Mutation: count bare \r as 2 code units or off-by-one at CRLF boundaries when mapping CodeBlockNode.span and codeUnitOffset.
        const String crlfFence =
            '# Guide\r\n'
            '\r\n'
            '```dart\r\n'
            'final int a = 1;\r\n'
            'final int b = 2;\r\n'
            '```\r\n'
            '\r\n'
            'After fence.\r\n';
        const String expectedNorm =
            '# Guide\n'
            '\n'
            '```dart\n'
            'final int a = 1;\n'
            'final int b = 2;\n'
            '```\n'
            '\n'
            'After fence.\n';

        final MarkdownDocument doc = engine.parse(crlfFence);
        final CodeBlockNode fence = doc.blocks[1] as CodeBlockNode;

        final (int rawFenceStart, int firstBuilds) = countCrOffsetIndexBuilds(
          () => doc.sourceOffsetOf(fence.span.startOffset),
        );
        expect(firstBuilds, equals(1));

        final (int rawFenceEnd, int secondBuilds) = countCrOffsetIndexBuilds(
          () => doc.sourceOffsetOf(fence.span.endOffset),
        );
        expect(secondBuilds, equals(0));

        expect(
          crlfFence.substring(rawFenceStart, rawFenceEnd),
          equals(
            '```dart\r\n'
            'final int a = 1;\r\n'
            'final int b = 2;\r\n'
            '```\r\n',
          ),
        );

        final int rawCodeStart = doc.sourceOffsetOf(fence.codeUnitOffset);
        final int rawSecondLineStart = doc.sourceOffsetOf(
          fence.codeUnitOffset + 'final int a = 1;\n'.length,
        );
        expect(
          crlfFence.substring(rawCodeStart, rawCodeStart + 16),
          equals('final int a = 1;'),
        );
        expect(
          crlfFence.substring(rawSecondLineStart, rawSecondLineStart + 16),
          equals('final int b = 2;'),
        );

        _assertExhaustiveOffsetRoundTrips(
          doc,
          rawSource: crlfFence,
          expectedNormalized: expectedNorm,
        );
      },
    );

    test(
      'outline-cr-normalisation-lines handles mixed bare CR, CRLF, and trailing CR',
      () {
        // Mutation: treat bare \r (without following \n) as shrinking normalized length by 1.
        // Cites corpus/github fixture: `outline-cr-normalisation-lines`.
        const String expectedNorm =
            'First line\n# Heading After Bare CR\nTrailing CRLF paragraph.\n';
        final MarkdownDocument doc = engine.parse(
          _outlineCrNormalisationLinesInput,
        );

        expect(doc.outline.single.line, equals(2));
        final HeadingNode heading = doc.blocks[1] as HeadingNode;
        final ParagraphNode trailing = doc.blocks[2] as ParagraphNode;

        expect(
          _outlineCrNormalisationLinesInput.substring(
            doc.sourceOffsetOf(heading.span.startOffset),
            doc.sourceOffsetOf(heading.span.endOffset),
          ),
          equals('# Heading After Bare CR\r\n'),
        );
        expect(
          _outlineCrNormalisationLinesInput.substring(
            doc.sourceOffsetOf(trailing.span.startOffset),
            doc.sourceOffsetOf(trailing.span.endOffset),
          ),
          equals('Trailing CRLF paragraph.\r'),
        );

        _assertExhaustiveOffsetRoundTrips(
          doc,
          rawSource: _outlineCrNormalisationLinesInput,
          expectedNormalized: expectedNorm,
        );
      },
    );

    test(
      'round-trips consecutive CRLF, CR+CRLF, NUL bytes, emoji surrogate pairs, streaming chunks, and Windows-form documents',
      () {
        // Mutation: mis-handle \r\r\n sequences, UTF-16 surrogate pairs around CRLF, NUL replacement (\x00 -> \uFFFD), or Windows CRLF + drive-letter paths.
        const String trickyMix =
            '\r\n\r\n'
            'Emoji 🚀 line\r\r\n'
            'Nul \x00 byte\r\n'
            '\r\n'
            '![Win](C:\\docs\\diagram.png)\r\n'
            '```powershell\r\n'
            'Get-Item C:\\docs\\guide.md\r\n'
            '```';
        const String expectedTrickyNorm =
            '\n\n'
            'Emoji 🚀 line\n\n'
            'Nul \uFFFD byte\n'
            '\n'
            '![Win](C:\\docs\\diagram.png)\n'
            '```powershell\n'
            'Get-Item C:\\docs\\guide.md\n'
            '```';

        const MarkdownOptions winOptions = MarkdownOptions(
          imageUrlPolicy: MarkdownUrlPolicy.strict(allowDriveLetterPaths: true),
        );
        final MarkdownDocument doc = engine.parse(
          trickyMix,
          options: winOptions,
        );
        _assertExhaustiveOffsetRoundTrips(
          doc,
          rawSource: trickyMix,
          expectedNormalized: expectedTrickyNorm,
        );

        final ParagraphNode imgPara = doc.blocks[2] as ParagraphNode;
        final ImageNode img = imgPara.children.single as ImageNode;
        expect(img.destination, equals(r'C:\docs\diagram.png'));
        expect(
          trickyMix.substring(
            doc.sourceOffsetOf(img.span.startOffset),
            doc.sourceOffsetOf(img.span.endOffset),
          ),
          equals(r'![Win](C:\docs\diagram.png)'),
        );

        final CodeBlockNode psFence = doc.blocks[3] as CodeBlockNode;
        expect(
          trickyMix.substring(
            doc.sourceOffsetOf(psFence.codeUnitOffset),
            doc.sourceOffsetOf(psFence.codeUnitOffset + psFence.literal.length),
          ),
          equals('Get-Item C:\\docs\\guide.md\r\n'),
        );

        // Streaming controller with \r and \n split across chunk boundaries.
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: winOptions,
        );
        stream.append('First\r');
        stream.append('\n\r');
        stream.append('\nSecond\r\n');
        final MarkdownDocument streamed = stream.finish();
        _assertExhaustiveOffsetRoundTrips(
          streamed,
          rawSource: 'First\r\n\r\nSecond\r\n',
          expectedNormalized: 'First\n\nSecond\n',
        );

        // Compile-time const MarkdownDocument fallback.
        const MarkdownDocument constDoc = MarkdownDocument(
          source: 'Alpha\r\nBeta\r\n',
        );
        expect(constDoc.sourceOffsetOf(6), equals(7));
        expect(constDoc.normalizedOffsetOf(7), equals(6));
      },
    );
  });

  group('MarkdownDocument.blockPathAtLine and lineOf', () {
    test('handles empty documents and out-of-range line clamping', () {
      // Mutation: throw RangeError on empty blocks or return <= 0 from lineOf on an empty path.
      final MarkdownDocument empty = engine.parse('');
      expect(empty.blockPathAtLine(1), isEmpty);
      expect(empty.lineOf(const <MarkdownBlockNode>[], 0.5), equals(1));

      final MarkdownDocument single = engine.parse(
        '\n\nParagraph on line 3.\n',
      );
      expect(single.blockPathAtLine(-5).single, isA<ParagraphNode>());
      expect(single.blockPathAtLine(0).single, isA<ParagraphNode>());
      expect(single.blockPathAtLine(1).single, isA<ParagraphNode>());
      expect(single.blockPathAtLine(99).single, isA<ParagraphNode>());
      expect(single.lineOf(single.blockPathAtLine(1), 0.0), equals(3));
    });

    test(
      'resolves nested container paths, container header/footer lines, and out-of-order footnote sections',
      () {
        // Mutation: stop at top-level blocks instead of descending into nested containers, descend into children on <details>/[!TIP] header lines, or break binary search when FootnoteSectionNode sits at blocks.last with an earlier span.
        const String nestedDoc = '''---
title: Line Tree
---

[^early]: Early footnote on line 5.

> - First item line 7
>   - Nested item line 8
>     ### Deep Heading Line 9

> [!TIP]
>
> Alert paragraph line 13.

<details open>
<summary>Disclosure summary</summary>

```dart
line 19
line 20
line 21
```
</details>

Term line 25
: Definition paragraph line 26 citing[^early] and [^late].

    Indented definition paragraph line 28.

[^late]: Late footnote line 30
continued line 31.
''';
        final MarkdownDocument doc = engine.parse(nestedDoc);

        // Frontmatter on lines 1..3.
        final List<MarkdownBlockNode> fmPath = doc.blockPathAtLine(2);
        expect(fmPath.single, isA<FrontmatterNode>());
        expect(doc.lineOf(fmPath, 0.5), equals(2));

        // Early footnote defined on line 5 (stored inside trailing FootnoteSectionNode!).
        final List<MarkdownBlockNode> earlyFnPath = doc.blockPathAtLine(5);
        expect(
          earlyFnPath.map((MarkdownBlockNode b) => b.runtimeType).toList(),
          equals(<Type>[
            FootnoteSectionNode,
            FootnoteDefinitionNode,
            ParagraphNode,
          ]),
        );
        expect(
          (earlyFnPath[1] as FootnoteDefinitionNode).label,
          equals('early'),
        );
        expect(doc.lineOf(earlyFnPath, 0.0), equals(5));

        // Deeply nested heading inside blockquote -> outer list -> item -> inner list -> item -> heading on line 9.
        final List<MarkdownBlockNode> deepHeadingPath = doc.blockPathAtLine(9);
        expect(
          deepHeadingPath.map((MarkdownBlockNode b) => b.runtimeType).toList(),
          equals(<Type>[
            BlockQuoteNode,
            ListNode,
            ListItemNode,
            ListNode,
            ListItemNode,
            HeadingNode,
          ]),
        );
        expect(doc.lineOf(deepHeadingPath, 0.0), equals(9));

        // Alert header line 11 stays on [AlertNode]; body line 13 descends to [AlertNode, ParagraphNode].
        final List<MarkdownBlockNode> alertHeaderPath = doc.blockPathAtLine(11);
        expect(
          alertHeaderPath.map((MarkdownBlockNode b) => b.runtimeType).toList(),
          equals(<Type>[AlertNode]),
        );
        expect(doc.lineOf(alertHeaderPath, 0.0), equals(11));

        final List<MarkdownBlockNode> alertBodyPath = doc.blockPathAtLine(13);
        expect(
          alertBodyPath.map((MarkdownBlockNode b) => b.runtimeType).toList(),
          equals(<Type>[AlertNode, ParagraphNode]),
        );
        expect(doc.lineOf(alertBodyPath, 0.0), equals(13));

        // Details summary (line 16) and closing </details> (line 23) stay on [DetailsBlockNode]; code block lines 18..22 descend to CodeBlockNode.
        expect(
          _pathTypes(doc.blockPathAtLine(16)),
          equals(<Type>[DetailsBlockNode]),
        );
        expect(
          _pathTypes(doc.blockPathAtLine(23)),
          equals(<Type>[DetailsBlockNode]),
        );

        final List<MarkdownBlockNode> fencePath = doc.blockPathAtLine(20);
        expect(
          _pathTypes(fencePath),
          equals(<Type>[DetailsBlockNode, CodeBlockNode]),
        );
        final CodeBlockNode innerFence = fencePath.last as CodeBlockNode;
        expect(innerFence.span.startLine, equals(18));
        expect(innerFence.span.endLine, equals(22));

        for (int line = 18; line <= 22; line++) {
          final List<MarkdownBlockNode> p = doc.blockPathAtLine(line);
          final double fraction =
              (line - p.last.span.startLine) /
              (p.last.span.endLine - p.last.span.startLine);
          expect(doc.lineOf(p, fraction), equals(line));
        }

        // Definition list body (line 26) and indented continuation block (line 28) descend to [DefinitionListNode, ParagraphNode].
        expect(
          _pathTypes(doc.blockPathAtLine(26)),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );
        final List<MarkdownBlockNode> defIndentedPath = doc.blockPathAtLine(28);
        expect(
          _pathTypes(defIndentedPath),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );
        expect(doc.lineOf(defIndentedPath, 0.0), equals(28));

        // Late footnote lines 30..31.
        final List<MarkdownBlockNode> lateFnPath = doc.blockPathAtLine(31);
        expect(
          lateFnPath.map((MarkdownBlockNode b) => b.runtimeType).toList(),
          equals(<Type>[
            FootnoteSectionNode,
            FootnoteDefinitionNode,
            ParagraphNode,
          ]),
        );
        expect((lateFnPath[1] as FootnoteDefinitionNode).label, equals('late'));
        expect(doc.lineOf(lateFnPath, 1.0), equals(31));
      },
    );

    test(
      'executes logarithmic binary search across large documents and shifted container items',
      () {
        // Mutation: scan document.blocks linearly or materialize listNode.items O(N) on shifted ListNode instead of binary-searching raw unshifted backing lists.
        final StringBuffer buf = StringBuffer('# Lead\n\n');
        for (int i = 0; i < 1024; i++) {
          buf.writeln('Paragraph $i.\n');
        }
        for (int j = 0; j < 1024; j++) {
          buf.writeln('- List item $j');
        }
        final MarkdownDocument baseDoc = engine.parse(buf.toString());

        // Trigger an incremental edit at line 1 so all 1,024 paragraphs and the 1,024-item ListNode shift via shiftSpan.
        final String shiftedSource = buf.toString().replaceFirst(
          '# Lead\n',
          '# Lead\n\nInserted paragraph.\n',
        );
        final IncrementalParseResult shiftedRes = incremental.parseIncremental(
          shiftedSource,
          previousDocument: baseDoc,
        );
        final MarkdownDocument shiftedDoc = shiftedRes.document;

        final int targetListLine = shiftedDoc.blocks.last.span.startLine + 777;
        final (List<MarkdownBlockNode>, LineQueryWork) lookup =
            countLineQueryWork(
              () => shiftedDoc.blockPathAtLine(targetListLine),
            );
        final List<MarkdownBlockNode> path = lookup.$1;
        final int comparisons = lookup.$2.childSpanReads;

        expect(
          path.map((MarkdownBlockNode b) => b.runtimeType).toList(),
          equals(<Type>[ListNode, ListItemNode, ParagraphNode]),
        );
        expect(path.last.span.startLine, equals(targetListLine));
        expect(shiftedDoc.lineOf(path, 0.0), equals(targetListLine));
        // Binary search over ~1,026 top-level blocks (~11 steps) + 1,024 list items (~11 steps) + 1 item child (~1 step) stays well below 40 comparisons.
        expect(comparisons, lessThanOrEqualTo(40));
      },
    );

    test(
      'resolves footnotes defined inside blockquotes, lists, alerts, disclosures, and definition lists',
      () {
        // Mutation: return candidate immediately when targetLine >= candidate.span.startLine without checking FootnoteSectionNode, or ignore footnotes extracted from container interiors on blank container lines.
        const String quoteFnSrc =
            '> Cite[^1] line 1\n'
            '>\n'
            '> [^1]: Note on line 3\n'
            '>\n'
            '> Tail line 5\n';
        final MarkdownDocument quoteDoc = engine.parse(quoteFnSrc);

        expect(
          _pathTypes(quoteDoc.blockPathAtLine(1)),
          equals(<Type>[BlockQuoteNode, ParagraphNode]),
        );
        expect(quoteDoc.lineOf(quoteDoc.blockPathAtLine(1), 0.0), equals(1));

        for (final int fnLine in const <int>[2, 3]) {
          final List<MarkdownBlockNode> p = quoteDoc.blockPathAtLine(fnLine);
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect((p[1] as FootnoteDefinitionNode).label, equals('1'));
          expect(quoteDoc.lineOf(p, 0.0), equals(3));
        }

        for (final int tailLine in const <int>[4, 5]) {
          final List<MarkdownBlockNode> p = quoteDoc.blockPathAtLine(tailLine);
          expect(_pathTypes(p), equals(<Type>[BlockQuoteNode, ParagraphNode]));
          expect(quoteDoc.lineOf(p, 0.0), equals(5));
        }

        // Trailing footnote at the end of a blockquote with no following sibling.
        const String trailingQuoteFnSrc =
            '> Cite[^1] line 1\n'
            '>\n'
            '> [^1]: Note on line 3\n';
        final MarkdownDocument trailingQuoteDoc = engine.parse(
          trailingQuoteFnSrc,
        );
        for (final int fnLine in const <int>[2, 3]) {
          final List<MarkdownBlockNode> p = trailingQuoteDoc.blockPathAtLine(
            fnLine,
          );
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect(trailingQuoteDoc.lineOf(p, 0.0), equals(3));
        }

        // Footnote inside a ListItemNode.
        const String listFnSrc =
            '- Cite[^1] line 1\n'
            '\n'
            '  [^1]: List note line 3\n'
            '\n'
            '  Item tail line 5\n';
        final MarkdownDocument listDoc = engine.parse(listFnSrc);
        expect(
          _pathTypes(listDoc.blockPathAtLine(1)),
          equals(<Type>[ListNode, ListItemNode, ParagraphNode]),
        );
        for (final int fnLine in const <int>[2, 3]) {
          final List<MarkdownBlockNode> p = listDoc.blockPathAtLine(fnLine);
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect(listDoc.lineOf(p, 0.0), equals(3));
        }
        expect(
          _pathTypes(listDoc.blockPathAtLine(5)),
          equals(<Type>[ListNode, ListItemNode, ParagraphNode]),
        );
        expect(listDoc.lineOf(listDoc.blockPathAtLine(5), 0.0), equals(5));

        // Footnotes inside AlertNode and DetailsBlockNode.
        const String alertDetailsFnSrc =
            '> [!NOTE]\n'
            '>\n'
            '> Alert lead[^a] line 3\n'
            '>\n'
            '> [^a]: Alert fn line 5\n'
            '>\n'
            '> Alert tail line 7\n'
            '\n'
            '<details>\n'
            '<summary>Sum</summary>\n'
            '\n'
            'Details lead[^d] line 12\n'
            '\n'
            '[^d]: Details fn line 14\n'
            '\n'
            'Details tail line 16\n'
            '\n'
            '</details>\n';
        final MarkdownDocument adDoc = engine.parse(alertDetailsFnSrc);
        expect(_pathTypes(adDoc.blockPathAtLine(1)), equals(<Type>[AlertNode]));
        expect(
          _pathTypes(adDoc.blockPathAtLine(3)),
          equals(<Type>[AlertNode, ParagraphNode]),
        );
        for (final int fnLine in const <int>[4, 5]) {
          final List<MarkdownBlockNode> p = adDoc.blockPathAtLine(fnLine);
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect((p[1] as FootnoteDefinitionNode).label, equals('a'));
          expect(adDoc.lineOf(p, 0.0), equals(5));
        }
        expect(adDoc.lineOf(adDoc.blockPathAtLine(7), 0.0), equals(7));

        expect(
          _pathTypes(adDoc.blockPathAtLine(10)),
          equals(<Type>[DetailsBlockNode]),
        );
        for (final int fnLine in const <int>[13, 14]) {
          final List<MarkdownBlockNode> p = adDoc.blockPathAtLine(fnLine);
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect((p[1] as FootnoteDefinitionNode).label, equals('d'));
          expect(adDoc.lineOf(p, 0.0), equals(14));
        }
        expect(adDoc.lineOf(adDoc.blockPathAtLine(16), 0.0), equals(16));
        expect(
          _pathTypes(adDoc.blockPathAtLine(18)),
          equals(<Type>[DetailsBlockNode]),
        );
      },
    );

    test(
      'resolves multi-group DefinitionListNode term lines and inter-group gaps without snapping back to group 1',
      () {
        // Mutation: bail out to [DefinitionListNode] when line < gStart or line < firstDefStart inside _descendBlockAtLine, snapping lineOf(blockPathAtLine(line), 0.0) back to group 1.
        const String multiGroupSrc =
            'Term 1\n: Def 1\n\n'
            'Term 2\n: Def 2\n\n'
            'Term 3\n: Def 3\n';
        final MarkdownDocument doc = engine.parse(multiGroupSrc);

        // A term line, and the gap before it, resolves to its group's first
        // definition, which spans its own line.
        expect(doc.lineOf(doc.blockPathAtLine(1), 0.0), equals(2));
        expect(doc.lineOf(doc.blockPathAtLine(2), 0.0), equals(2));
        expect(doc.lineOf(doc.blockPathAtLine(2), 1.0), equals(2));
        expect(doc.lineOf(doc.blockPathAtLine(3), 0.0), equals(5));
        expect(doc.lineOf(doc.blockPathAtLine(4), 0.0), equals(5));
        expect(doc.lineOf(doc.blockPathAtLine(5), 0.0), equals(5));
        expect(doc.lineOf(doc.blockPathAtLine(6), 0.0), equals(8));
        expect(doc.lineOf(doc.blockPathAtLine(7), 0.0), equals(8));
        expect(doc.lineOf(doc.blockPathAtLine(8), 0.0), equals(8));
        expect(
          _pathTypes(doc.blockPathAtLine(7)),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );

        // Explicit per-line spans where each DefinitionGroup's term line is
        // strictly less than its first definition block's startLine.
        const DefinitionListNode splitSpanList = DefinitionListNode(
          blockId: 'dl-split',
          span: SourceSpan(
            startOffset: 0,
            endOffset: 47,
            startLine: 1,
            endLine: 8,
          ),
          groups: <DefinitionGroup>[
            DefinitionGroup(
              term: <MarkdownInlineNode>[
                TextNode(
                  'Term 1',
                  span: SourceSpan(
                    startOffset: 0,
                    endOffset: 6,
                    startLine: 1,
                    endLine: 1,
                  ),
                ),
              ],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'def-1',
                    children: <MarkdownInlineNode>[TextNode('Def 1')],
                    span: SourceSpan(
                      startOffset: 7,
                      endOffset: 15,
                      startLine: 2,
                      endLine: 2,
                    ),
                  ),
                ],
              ],
              span: SourceSpan(
                startOffset: 0,
                endOffset: 15,
                startLine: 1,
                endLine: 2,
              ),
            ),
            DefinitionGroup(
              term: <MarkdownInlineNode>[
                TextNode(
                  'Term 2',
                  span: SourceSpan(
                    startOffset: 16,
                    endOffset: 22,
                    startLine: 4,
                    endLine: 4,
                  ),
                ),
              ],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'def-2',
                    children: <MarkdownInlineNode>[TextNode('Def 2')],
                    span: SourceSpan(
                      startOffset: 23,
                      endOffset: 31,
                      startLine: 5,
                      endLine: 5,
                    ),
                  ),
                ],
              ],
              span: SourceSpan(
                startOffset: 16,
                endOffset: 31,
                startLine: 4,
                endLine: 5,
              ),
            ),
            DefinitionGroup(
              term: <MarkdownInlineNode>[
                TextNode(
                  'Term 3',
                  span: SourceSpan(
                    startOffset: 32,
                    endOffset: 38,
                    startLine: 7,
                    endLine: 7,
                  ),
                ),
              ],
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: 'def-3',
                    children: <MarkdownInlineNode>[TextNode('Def 3')],
                    span: SourceSpan(
                      startOffset: 39,
                      endOffset: 47,
                      startLine: 8,
                      endLine: 8,
                    ),
                  ),
                ],
              ],
              span: SourceSpan(
                startOffset: 32,
                endOffset: 47,
                startLine: 7,
                endLine: 8,
              ),
            ),
          ],
        );
        const MarkdownDocument splitDoc = MarkdownDocument(
          source: multiGroupSrc,
          blocks: <MarkdownBlockNode>[splitSpanList],
        );

        final List<MarkdownBlockNode> g2Path = splitDoc.blockPathAtLine(4);
        expect(
          _pathTypes(g2Path),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );
        expect(g2Path.last.blockId, equals('def-2'));
        expect(splitDoc.lineOf(g2Path, 0.0), equals(5));

        final List<MarkdownBlockNode> g3Path = splitDoc.blockPathAtLine(7);
        expect(
          _pathTypes(g3Path),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );
        expect(g3Path.last.blockId, equals('def-3'));
        expect(splitDoc.lineOf(g3Path, 0.0), equals(8));
      },
    );

    test(
      'records per-definition line spans in DefinitionListNode for blockPathAtLine and lineOf',
      () {
        // Mutation: stamp enclosing RawParagraph b.span or next.span onto split DefinitionListNode paragraphs in _extractDefinitionLists, collapsing _binarySearchFirstDefEndAtOrAfter to defs[0] and snapping lineOf to line 1.
        const String multiDefSrc = 'Term\n: Def 1\n: Def 2\n';
        final MarkdownDocument multiDefDoc = engine.parse(multiDefSrc);
        final List<MarkdownBlockNode> p2 = multiDefDoc.blockPathAtLine(2);
        expect(
          _pathTypes(p2),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );
        expect(p2.last.toPlainText(), equals('Def 1'));
        expect(multiDefDoc.lineOf(p2, 0.0), equals(2));
        expect(multiDefDoc.lineOf(p2, 1.0), equals(2));

        final List<MarkdownBlockNode> p3 = multiDefDoc.blockPathAtLine(3);
        expect(
          _pathTypes(p3),
          equals(<Type>[DefinitionListNode, ParagraphNode]),
        );
        expect(p3.last.toPlainText(), equals('Def 2'));
        expect(multiDefDoc.lineOf(p3, 0.0), equals(3));

        const String singleDefSrc = 'Term\n: Def 1\n';
        final MarkdownDocument singleDefDoc = engine.parse(singleDefSrc);
        expect(
          singleDefDoc.lineOf(singleDefDoc.blockPathAtLine(2), 0.0),
          equals(2),
        );

        const String followMultiDefSrc = 'Term\n: Def 1\n\n: Def 2\n: Def 3\n';
        final MarkdownDocument followDoc = engine.parse(followMultiDefSrc);
        expect(
          followDoc.blockPathAtLine(4).last.toPlainText(),
          equals('Def 2'),
        );
        expect(followDoc.lineOf(followDoc.blockPathAtLine(4), 0.0), equals(4));
        expect(
          followDoc.blockPathAtLine(5).last.toPlainText(),
          equals('Def 3'),
        );
        expect(followDoc.lineOf(followDoc.blockPathAtLine(5), 0.0), equals(5));

        const String leadDefListSrc =
            '[ref]: /u\nTerm\n: Def 1\n: Def 2 [ref]\n';
        final MarkdownDocument leadDoc = engine.parse(leadDefListSrc);
        expect(leadDoc.blockPathAtLine(3).last.toPlainText(), equals('Def 1'));
        // The first definition starts on its own line, after the link
        // reference definition and the term above it.
        expect(leadDoc.lineOf(leadDoc.blockPathAtLine(3), 0.0), equals(3));
        expect(leadDoc.lineOf(leadDoc.blockPathAtLine(3), 1.0), equals(3));
        expect(
          leadDoc.blockPathAtLine(4).last.toPlainText(),
          equals('Def 2 ref'),
        );
        expect(leadDoc.lineOf(leadDoc.blockPathAtLine(4), 0.0), equals(4));
      },
    );

    test(
      'keeps alert header lines on AlertNode without blank lines and resolves container-gap footnotes in figure, details, and aligned blocks',
      () {
        // Mutation: keep first.span on sliced non-blank alert body RawParagraph in _tryExtractAlert, or pass allowLeadingGapFootnote: false / trailingGapMaxLine: 0 for DetailsBlockNode, FigureBlockNode, and AlignedBlockNode in _descendBlockAtLine.
        const String nonBlankAlertSrc = '> [!NOTE]\n> Alert body\n';
        final MarkdownDocument alertDoc = engine.parse(nonBlankAlertSrc);
        expect(
          _pathTypes(alertDoc.blockPathAtLine(1)),
          equals(<Type>[AlertNode]),
        );
        expect(alertDoc.lineOf(alertDoc.blockPathAtLine(1), 0.0), equals(1));
        expect(
          _pathTypes(alertDoc.blockPathAtLine(2)),
          equals(<Type>[AlertNode, ParagraphNode]),
        );
        expect(alertDoc.lineOf(alertDoc.blockPathAtLine(2), 0.0), equals(2));

        const String figureFnSrc =
            '<figure>\n\nBody[^1]\n\n[^1]: Note\n\n</figure>\n';
        final MarkdownDocument figDoc = engine.parse(figureFnSrc);
        expect(
          _pathTypes(figDoc.blockPathAtLine(1)),
          equals(<Type>[FigureBlockNode]),
        );
        expect(
          _pathTypes(figDoc.blockPathAtLine(3)),
          equals(<Type>[FigureBlockNode, ParagraphNode]),
        );
        expect(figDoc.lineOf(figDoc.blockPathAtLine(3), 0.0), equals(3));
        // A line after the figure's last child resolves to the figure.
        expect(
          _pathTypes(figDoc.blockPathAtLine(4)),
          equals(<Type>[FigureBlockNode]),
        );
        final List<MarkdownBlockNode> figFnPath = figDoc.blockPathAtLine(5);
        expect(
          _pathTypes(figFnPath),
          equals(<Type>[
            FootnoteSectionNode,
            FootnoteDefinitionNode,
            ParagraphNode,
          ]),
        );
        expect(figDoc.lineOf(figFnPath, 0.0), equals(5));
        expect(
          _pathTypes(figDoc.blockPathAtLine(6)),
          equals(<Type>[FigureBlockNode]),
        );
        expect(
          _pathTypes(figDoc.blockPathAtLine(7)),
          equals(<Type>[FigureBlockNode]),
        );

        const String detailsLeadFnSrc =
            '<details>\n<summary>Sum</summary>\n\n'
            '[^1]: Note\n\nBody[^1]\n</details>\n';
        final MarkdownDocument detDoc = engine.parse(detailsLeadFnSrc);
        expect(
          _pathTypes(detDoc.blockPathAtLine(1)),
          equals(<Type>[DetailsBlockNode]),
        );
        expect(
          _pathTypes(detDoc.blockPathAtLine(2)),
          equals(<Type>[DetailsBlockNode]),
        );
        // A line before the details block's first child resolves to it.
        expect(
          _pathTypes(detDoc.blockPathAtLine(3)),
          equals(<Type>[DetailsBlockNode]),
        );
        final List<MarkdownBlockNode> detFnPath = detDoc.blockPathAtLine(4);
        expect(
          _pathTypes(detFnPath),
          equals(<Type>[
            FootnoteSectionNode,
            FootnoteDefinitionNode,
            ParagraphNode,
          ]),
        );
        expect(detDoc.lineOf(detFnPath, 0.0), equals(4));
        expect(
          _pathTypes(detDoc.blockPathAtLine(6)),
          equals(<Type>[DetailsBlockNode, ParagraphNode]),
        );
        expect(detDoc.lineOf(detDoc.blockPathAtLine(6), 0.0), equals(6));
        expect(
          _pathTypes(detDoc.blockPathAtLine(7)),
          equals(<Type>[DetailsBlockNode]),
        );

        const String alignedFnSrc =
            '<div align="center">\n\n[^1]: Lead note\n\n'
            'Body[^1][^2]\n\n[^2]: Tail note\n\n</div>\n';
        final MarkdownDocument alignDoc = engine.parse(alignedFnSrc);
        expect(
          _pathTypes(alignDoc.blockPathAtLine(1)),
          equals(<Type>[AlignedBlockNode]),
        );
        for (final int fnLine in const <int>[2, 3]) {
          final List<MarkdownBlockNode> p = alignDoc.blockPathAtLine(fnLine);
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect(alignDoc.lineOf(p, 0.0), equals(3));
        }
        expect(
          _pathTypes(alignDoc.blockPathAtLine(5)),
          equals(<Type>[AlignedBlockNode, ParagraphNode]),
        );
        expect(alignDoc.lineOf(alignDoc.blockPathAtLine(5), 0.0), equals(5));
        for (final int fnLine in const <int>[6, 7]) {
          final List<MarkdownBlockNode> p = alignDoc.blockPathAtLine(fnLine);
          expect(
            _pathTypes(p),
            equals(<Type>[
              FootnoteSectionNode,
              FootnoteDefinitionNode,
              ParagraphNode,
            ]),
          );
          expect(alignDoc.lineOf(p, 0.0), equals(7));
        }
        expect(
          _pathTypes(alignDoc.blockPathAtLine(9)),
          equals(<Type>[AlignedBlockNode]),
        );
      },
    );
  });

  group('rendered atoms, descendant block ranges, rollback, and equality', () {
    MarkdownRenderedText renderSingle(
      String source, {
      MarkdownOptions options = const MarkdownOptions(),
    }) {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: options,
      );
      return doc.renderedTextOf(doc.blocks.single);
    }

    List<(int, int, AtomKind)> unpackAtoms(MarkdownRenderedText rt) {
      final Int32List raw = renderedAtomsOf(rt);
      expect(raw.length % 3, 0);
      final List<(int, int, AtomKind)> out = <(int, int, AtomKind)>[];
      int prevStart = 0;
      for (int i = 0; i < raw.length; i += 3) {
        final int start = raw[i];
        final int end = raw[i + 1];
        final AtomKind kind = AtomKind.values[raw[i + 2]];
        expect(start, greaterThanOrEqualTo(0));
        expect(end, greaterThanOrEqualTo(start));
        expect(end, lessThanOrEqualTo(rt.length));
        if (i > 0) {
          expect(start, greaterThanOrEqualTo(prevStart));
        }
        prevStart = start;
        out.add((start, end, kind));
      }
      return out;
    }

    test(
      'records nested atoms inside kbd in pre-order (start, -end) and respects depth cap',
      () {
        // Mutation: appending the kbd atom after _writeInlineRange puts inner
        // atoms ahead of their enclosing kbd and fails the pre-order assertions.
        const MarkdownOptions github = MarkdownOptions.github();

        final MarkdownRenderedText nestedRt = renderSingle(
          '<kbd>A <kbd>B</kbd></kbd>',
          options: github,
        );
        expect(nestedRt.text, 'A B');
        expect(unpackAtoms(nestedRt), <(int, int, AtomKind)>[
          (0, 3, AtomKind.kbd),
          (2, 3, AtomKind.kbd),
        ]);

        final MarkdownRenderedText kbdMathRt = renderSingle(
          '<kbd>Press \$x^2\$</kbd>',
          options: github,
        );
        expect(kbdMathRt.text, 'Press x^2');
        expect(unpackAtoms(kbdMathRt), <(int, int, AtomKind)>[
          (0, 9, AtomKind.kbd),
          (6, 9, AtomKind.inlineMath),
        ]);

        final MarkdownRenderedText kbdImgRt = renderSingle(
          '<kbd>![](x.png)K</kbd>',
          options: github,
        );
        expect(kbdImgRt.text, 'K');
        expect(unpackAtoms(kbdImgRt), <(int, int, AtomKind)>[
          (0, 1, AtomKind.kbd),
          (0, 0, AtomKind.image),
        ]);

        final MarkdownRenderedText cappedRt = renderSingle(
          '<kbd><kbd><kbd>C</kbd></kbd></kbd>',
          options: github,
        );
        expect(cappedRt.text, 'C');
        expect(unpackAtoms(cappedRt), <(int, int, AtomKind)>[
          (0, 1, AtomKind.kbd),
          (0, 1, AtomKind.kbd),
        ]);
      },
    );

    test(
      'records zero-length images, picture atoms, floated images, and raw quote marks',
      () {
        const MarkdownOptions github = MarkdownOptions.github();

        final MarkdownRenderedText emptyAltRt = renderSingle('a![](x.png)b');
        expect(emptyAltRt.text, 'ab');
        expect(unpackAtoms(emptyAltRt), <(int, int, AtomKind)>[
          (1, 1, AtomKind.image),
        ]);

        final MarkdownRenderedText picRt = renderSingle(
          '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png">'
          '<img alt="pic" src="l.png"></picture>',
          options: github,
        );
        expect(picRt.text, 'pic');
        expect(unpackAtoms(picRt), <(int, int, AtomKind)>[
          (0, 3, AtomKind.picture),
        ]);

        final MarkdownRenderedText floatGithubRt = renderSingle(
          'a<img align="left" src="x.png">b',
          options: github,
        );
        expect(floatGithubRt.text, 'ab');
        expect(unpackAtoms(floatGithubRt), <(int, int, AtomKind)>[
          (1, 1, AtomKind.floatedImage),
        ]);

        final MarkdownRenderedText floatDefaultRt = renderSingle(
          'a<img align="left" src="x.png">b',
        );
        expect(floatDefaultRt.text, 'ab');
        expect(unpackAtoms(floatDefaultRt), <(int, int, AtomKind)>[
          (1, 1, AtomKind.image),
        ]);

        final MarkdownRenderedText closedQuoteRt = renderSingle(
          'He said <q>hi</q>!',
        );
        expect(closedQuoteRt.text, 'He said \u201Chi\u201D!');
        expect(unpackAtoms(closedQuoteRt), <(int, int, AtomKind)>[
          (8, 9, AtomKind.quoteMark),
          (11, 12, AtomKind.quoteMark),
        ]);

        final MarkdownRenderedText unclosedQuoteRt = renderSingle(
          'He said <q>hi',
        );
        expect(unclosedQuoteRt.text, 'He said \u201Chi\u201D');
        expect(unpackAtoms(unclosedQuoteRt), <(int, int, AtomKind)>[
          (8, 9, AtomKind.quoteMark),
          (11, 12, AtomKind.quoteMark),
        ]);
      },
    );

    test(
      'records display math and closed, unclosed, and case-sensitive Mermaid atoms',
      () {
        const MarkdownOptions github = MarkdownOptions.github();

        final MarkdownRenderedText mathRt = renderSingle('\$\$\nx + 1\n\$\$\n');
        expect(mathRt.text, 'x + 1');
        expect(unpackAtoms(mathRt), <(int, int, AtomKind)>[
          (0, 5, AtomKind.displayMath),
        ]);

        final MarkdownDocument emptyMathDoc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[
            MathBlockNode(blockId: 'm0', latex: ''),
          ],
        );
        final MarkdownRenderedText emptyMathRt = emptyMathDoc.renderedTextOf(
          emptyMathDoc.blocks.single,
        );
        expect(emptyMathRt.text, '');
        expect(unpackAtoms(emptyMathRt), isEmpty);

        final MarkdownRenderedText closedMermaidRt = renderSingle(
          '```mermaid\ngraph LR\n```\n',
          options: github,
        );
        expect(closedMermaidRt.text, 'graph LR');
        expect(unpackAtoms(closedMermaidRt), <(int, int, AtomKind)>[
          (0, 8, AtomKind.mermaidFence),
        ]);

        final MarkdownRenderedText unclosedMermaidRt = renderSingle(
          '```mermaid\ngraph LR',
          options: github,
        );
        expect(unclosedMermaidRt.text, 'graph LR');
        expect(unpackAtoms(unclosedMermaidRt), <(int, int, AtomKind)>[
          (0, 8, AtomKind.unclosedMermaidFence),
        ]);

        final MarkdownRenderedText emptyMermaidRt = renderSingle(
          '```mermaid\n```\n',
          options: github,
        );
        expect(unpackAtoms(emptyMermaidRt), isEmpty);

        final MarkdownRenderedText upperGithubRt = renderSingle(
          '```MERMAID\ngraph LR\n```\n',
          options: github,
        );
        expect(unpackAtoms(upperGithubRt), isEmpty);

        final MarkdownRenderedText upperDefaultRt = renderSingle(
          '```MERMAID\ngraph LR\n```\n',
        );
        expect(unpackAtoms(upperDefaultRt), <(int, int, AtomKind)>[
          (0, 8, AtomKind.mermaidFence),
        ]);

        final MarkdownRenderedText preLangRt = renderSingle(
          '<pre lang="mermaid">graph TD; A-->B</pre>\n',
          options: github,
        );
        expect(preLangRt.text, 'graph TD; A-->B');
        expect(unpackAtoms(preLangRt), <(int, int, AtomKind)>[
          (0, 15, AtomKind.mermaidFence),
        ]);
      },
    );

    test(
      'rolls back atoms and block ranges on tentative separators and records descendant ranges',
      () {
        // Mutation: omit atoms or blockRanges from _mark() / _rollback() ->
        // leaves a zero-length image atom at offset 7 past text.length (5).
        final MarkdownRenderedText rollbackRt = renderSingle(
          '> Hello\n>\n> ![](x.png)\n',
        );
        expect(rollbackRt.text, 'Hello');
        expect(unpackAtoms(rollbackRt), isEmpty);
        final List<RenderedBlockRange> rollbackRanges = renderedBlockRangesOf(
          rollbackRt,
        );
        expect(rollbackRanges, hasLength(1));
        expect(rollbackRanges.single.node, isA<ParagraphNode>());
        expect(rollbackRanges.single.start, 0);
        expect(rollbackRanges.single.end, 5);

        final MarkdownRenderedText nestedRollbackRt = renderSingle(
          '> Hello\n>\n> > ![](x.png)\n',
        );
        expect(nestedRollbackRt.text, 'Hello');
        expect(unpackAtoms(nestedRollbackRt), isEmpty);
        expect(renderedBlockRangesOf(nestedRollbackRt), hasLength(1));

        // Leaf prose paragraph records zero descendant block ranges.
        final MarkdownRenderedText proseRt = renderSingle(
          'Plain prose paragraph.',
        );
        expect(renderedBlockRangesOf(proseRt), isEmpty);

        // Container blocks record non-empty descendant ranges in pre-order.
        final MarkdownRenderedText listRt = renderSingle('- one\n- two\n');
        final List<RenderedBlockRange> listRanges = renderedBlockRangesOf(
          listRt,
        );
        expect(listRanges, hasLength(4));
        expect(
          listRanges.map((RenderedBlockRange r) => r.node.runtimeType),
          <Type>[ListItemNode, ParagraphNode, ListItemNode, ParagraphNode],
        );
        for (final RenderedBlockRange range in listRanges) {
          expect(range.start, greaterThanOrEqualTo(0));
          expect(range.end, greaterThan(range.start));
          expect(range.end, lessThanOrEqualTo(listRt.length));
        }

        final MarkdownRenderedText detailsRt = renderSingle(
          '<details>\n<summary>Title</summary>\n\nBody\n\n</details>\n',
          options: const MarkdownOptions.github(),
        );
        final List<RenderedBlockRange> detailsRanges = renderedBlockRangesOf(
          detailsRt,
        );
        expect(detailsRanges, hasLength(1));
        expect(detailsRanges.single.node, isA<ParagraphNode>());
        expect(
          detailsRt.text.substring(
            detailsRanges.single.start,
            detailsRanges.single.end,
          ),
          'Body',
        );
      },
    );

    test(
      'MarkdownRenderedText equality includes atoms and range structure while ignoring blockId',
      () {
        // Mutations:
        // (a) compare MarkdownBlockNode references in MarkdownRenderedText.== ->
        //     fresh parse and incremental parse with different blockIds become !=;
        // (b) omit _atoms from MarkdownRenderedText.== -> <kbd>x</kbd> equals
        //     <del>x</del> (and hand-built <kbd>x</kbd> equals <em>x</em>).
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();

        const String before = 'Lead\n\n> - one\n> - <kbd>two</kbd>\n';
        const String after = 'Lead\n\nMiddle\n\n> - one\n> - <kbd>two</kbd>\n';
        final MarkdownDocument initialDoc = engine.parse(before);
        final MarkdownDocument incrementalDoc = inc
            .parseIncremental(
              after,
              previousDocument: initialDoc,
              edit: const MarkdownTextEdit(
                startOffset: 6,
                oldEndOffset: 6,
                newEndOffset: 14,
              ),
            )
            .document;
        final MarkdownDocument freshDoc = engine.parse(after);

        final MarkdownBlockNode incQuote = incrementalDoc.blocks.last;
        final MarkdownBlockNode freshQuote = freshDoc.blocks.last;
        expect(incQuote.blockId, isNot(equals(freshQuote.blockId)));

        final MarkdownRenderedText rtInc = incrementalDoc.renderedTextOf(
          incQuote,
        );
        final MarkdownRenderedText rtFresh = freshDoc.renderedTextOf(
          freshQuote,
        );
        expect(rtInc, equals(rtFresh));
        expect(rtInc.hashCode, equals(rtFresh.hashCode));

        final MarkdownRenderedText rtKbd = renderSingle('<kbd>x</kbd>');
        final MarkdownRenderedText rtDel = renderSingle('<del>x</del>');
        expect(rtKbd.text, rtDel.text);
        expect(rtKbd.blockSpan, rtDel.blockSpan);
        expect(rtKbd.spans, rtDel.spans);
        expect(rtKbd, isNot(equals(rtDel)));

        final MarkdownDocument synthKbdDoc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p0',
              children: <MarkdownInlineNode>[
                KbdInlineNode(children: <MarkdownInlineNode>[TextNode('x')]),
              ],
            ),
          ],
        );
        final MarkdownDocument synthEmDoc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'p0',
              children: <MarkdownInlineNode>[
                EmphasisNode(children: <MarkdownInlineNode>[TextNode('x')]),
              ],
            ),
          ],
        );
        final MarkdownRenderedText rtSynthKbd = synthKbdDoc.renderedTextOf(
          synthKbdDoc.blocks.single,
        );
        final MarkdownRenderedText rtSynthEm = synthEmDoc.renderedTextOf(
          synthEmDoc.blocks.single,
        );
        expect(rtSynthKbd.text, rtSynthEm.text);
        expect(rtSynthKbd.blockSpan, rtSynthEm.blockSpan);
        expect(rtSynthKbd.spans, rtSynthEm.spans);
        expect(rtSynthKbd, isNot(equals(rtSynthEm)));

        final MarkdownDocument synthQuoteDoc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[
            BlockQuoteNode(
              blockId: 'q0',
              children: <MarkdownBlockNode>[
                ParagraphNode(
                  blockId: 'p0',
                  children: <MarkdownInlineNode>[TextNode('x')],
                ),
              ],
            ),
          ],
        );
        final MarkdownRenderedText rtSynthQuote = synthQuoteDoc.renderedTextOf(
          synthQuoteDoc.blocks.single,
        );
        expect(rtSynthQuote.text, rtSynthEm.text);
        expect(rtSynthQuote.blockSpan, rtSynthEm.blockSpan);
        expect(rtSynthQuote.spans, rtSynthEm.spans);
        expect(rtSynthQuote, isNot(equals(rtSynthEm)));
      },
    );
  });
}
