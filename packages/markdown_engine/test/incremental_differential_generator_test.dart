import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/ast_walkers.dart'
    show collectOutlineFromBlocks;
import 'package:markdown_engine/src/block_parser.dart'
    show ResumableBoundaryTable;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/incremental.dart';
import 'package:test/test.dart';

import 'support/outline_oracle.dart';
import 'support/repo_root.dart';
import 'support/showcase.dart';

/// Deterministic Park-Miller (`MINSTD`, `a = 48271, m = 2^31 - 1`) PRNG so
/// every seed produces identical edit sequences across all Dart runtimes.
final class _ParkMillerRng {
  _ParkMillerRng(int seed)
    : _state = ((seed & 0x7FFFFFFF) == 0) ? 1 : (seed & 0x7FFFFFFF);

  int _state;

  int nextRaw() {
    _state = (_state * 48271) % 2147483647;
    return _state;
  }

  int nextInt(int max) => nextRaw() % max;
}

typedef _GeneratedEdit = ({
  String nextSource,
  MarkdownTextEdit edit,
  String description,
});

const List<String> _reviewBaseDocuments = <String>[
  // 0: Unclosed `$$` display math ahead of heading, image, and footnote.
  '# Title\n\n\$\$\nx + y\n\$\$\n\n## Trailing\n\nBody ![i](https://example.com/a.png)[^1].\n\n[^1]: Note.\n',
  // 1: Paragraph ahead of tight suffix bullet list.
  '# Title\n\nIntro paragraph.\n\n- Suffix item\n',
  // 2: Paragraph ahead of 4-space indented code block.
  '# Title\n\nParagraph.\n\n    indented code\n',
  // 3: Paragraph ahead of `<details>` disclosure block.
  '# Title\n\nMiddle.\n\n<details>\n<summary>Second</summary>\n\nBody 2\n</details>\n',
  // 4: Display math block ahead of heading and remote image without footnotes.
  '# Title\n\n\$\$\nx + y\n\$\$\n\n## Trailing\n\nBody ![i](https://example.com/a.png).\n',
  // 5: Multiline image alt text containing footnote citation.
  'Lead.\n\n![line1\nline2[^a]](https://example.com/i.png)\n\n[^a]: A.\n[^b]: B.\n',
  // 6: Uncited footnote containing heading with footnote citation.
  '# Doc\n\nLead.\n\nTail[^a].\n\n[^a]: Alpha.\n[^b]: Beta.\n[^u]:\n    ## Note [^a]\n',
  // 7: Uncited footnote chaining into another uncited footnote.
  '# Doc\n\nLead.\n\n[^a]: Alpha.\n[^u1]: Cites [^u2].\n[^u2]: Target.\n',
  // 8: Two-paragraph body for frontmatter insertion checks.
  'Paragraph 1.\n\nParagraph 2.\n',
  // 9: Leading `---\u00A0` delimiter with non-breaking space.
  '---\u00A0\n\nParagraph 1.\n\nParagraph 2.\n',
  // 10: Document with leading HTML comment and prose paragraphs.
  '<!-- header -->\n\n# Section\n\nMiddle text.\n\nTail paragraph.\n',
  // 11: Link-reference heading ahead of duplicate plain heading for slug-shift checks.
  '# [Intro][foo]\n\n# Intro\n\n[foo]: https://example.com\n',
  // 12: Reference-link expansion pair for output-budget and definition checks.
  '[x]: https://example.com/01234567890123456789012345\n\nA [x]\n\nB [x]\n',
  // 13: Figure whose caption cites a footnote ahead of a heading citing another.
  '<figure>\n\n# Intro[^a]\n\n<figcaption>Cap[^b]</figcaption>\n\n</figure>\n\n# Intro1\n\n[^a]: Alpha.\n',
  // 14: Details block whose summary and body cite footnotes in that order.
  '<details>\n<summary>Sum[^b]</summary>\n\nBody[^a]\n</details>\n\n# Tail\n\n[^a]: Alpha.\n[^b]: Beta.\n',
  // 15: YAML frontmatter ahead of two paragraphs.
  '---\ntitle: t\n---\n\nPara\n\nMore\n',
  // 16: TOML frontmatter ahead of a heading and a paragraph.
  '+++\ntitle = "t"\n+++\n\n# Head\n\nBody\n',
  // 17: Mixed-case/Unicode footnote labels and GitHub-divergent headings.
  '# Straße\n\n## 😀\n\n### Tab\there\n\nCite [^Note] [^Straße] [^UnDef].\n\n[^note]: Lowercase.\n[^STRASSE]: Uppercase.\n',
  // 18: Zero-definition figure with body and caption undefined footnotes plus dlsub heading.
  '<figure>\n\nBody [^UnDef]\n\n<figcaption>Cap [^UnDef2]</figcaption>\n</figure>\n\nTerm\n:   Def\n\n    # Straße\n\n    Sub [^UnDef]\n',
];

/// Text inserted at the start of the document, so an edit can create,
/// break, or push down frontmatter.
const List<String> _documentStartInsertions = <String>[
  '\n',
  'Lead.\n\n',
  '---\ntitle: fm\n---\n\n',
  '---\n',
  '+++\ntitle = "fm"\n+++\n\n',
  '-',
];

/// Lines inserted after one of the first three lines, inside or just after
/// any frontmatter.
const List<String> _nearStartLines = <String>[
  'key: v\n',
  '---\n',
  '\nAfter.\n',
  '+++\n',
];

const List<String> _structuralDeletables = <String>[
  '\n\$\$',
  '\n```',
  '\n~~~',
  '</details>',
  '</div>',
  '</figure>',
  '-->',
  '---',
  '[^1]',
  '[^1]:',
  '[^2]',
  '[^Note]',
  '[^note]:',
  '[^UnDef]',
  '<figcaption>',
  '<summary>',
  '[ref]:',
  '[foo]:',
  '[x]:',
  '*[HTML]:',
];

const List<String> _continuationFragments = <String>[
  '\n\n\$\$\na + b\n',
  '\n```dart\nx\n',
  '\n: Definition item',
  '\n===',
  '\n- First item',
  '\n---\n',
  '\r\n> quoted\r\n',
  ' [^1]',
  '\n\n[^1]: Footnote note.\n',
  '\n\n[ref]: https://example.com/ref "Ref"\n',
  '\n\n*[HTML]: HyperText Markup Language\n',
  '\n\n<figure>\n\nFigure body[^1]\n\n<figcaption>Caption[^2]</figcaption>\n\n</figure>\n',
  '\n\n[^2]: Second note.\n',
  '\n\n# Straße\n\n## 😀\n\n### Tab\there\n\nCite [^Note] [^UnDef].\n',
  '\n\n[^note]: Normalized note.\n',
  '\n\n[^STRASSE]: Sharp s note.\n',
  '\n\n<figure>\n\nBody [^UnDef]\n\n<figcaption>Cap [^UnDef2]</figcaption>\n</figure>\n',
];

const List<String> _replacementFragments = <String>[
  '<details>\n<summary>First</summary>\n\n<div>Body 1</div>\n</details>',
  '\$\$\nx + y',
  '```dart\nvoid f() {',
  '    indented code',
  '---\u00A0\ntitle: X\n---',
  '+++\ntitle = "X"\n+++',
  ': definition body',
  'Term\n: Def',
  '<div align="center">',
  '<figure>\n<figcaption>Cap</figcaption>',
  '- List item',
  '<!-- unclosed comment',
  '# Heading\r\n\r\nParagraph ![img](https://example.com/r.png)',
  'Paragraph citing [^1] and [ref] with HTML.',
  '[^1]: Footnote replacement.',
  '[ref]: https://example.com/updated',
  '*[HTML]: HyperText Spec',
  '# [Intro][foo]',
  '# Intro',
  'C [x]',
  '<figure>\n\n# Fig[^1]\n\n<figcaption>Cap[^2] [x]</figcaption>\n\n</figure>',
  '<details>\n<summary>Sum[^2] [ref]</summary>\n\nBody[^1] [x]\n</details>',
  '[^2]: Second replacement.',
  '# Straße\n\nCite [^Note] and [^Straße] and [^UnDef].',
  '# 😀\n\n## Tab\there\n\n[^note]: Lowercase def.',
  'Term\n:   Def\n\n    # Straße\n\n    Sub [^UnDef]',
  '<figure>\n\nBody [^UnDef]\n\n<figcaption>Cap [^UnDef2]</figcaption>\n</figure>',
];

/// Fixed seed set running in under a second while deterministically covering
/// cross-blank math, paragraph-interrupting list merges, list-into-indented-code
/// absorption, Type-6 HTML / `<details>` container capture, and definition-list
/// indented sub-parse headings (`5185` and `5421`).
final List<int> _defaultSeeds = List<int>.generate(64, (int i) => i + 1)
  ..add(220)
  ..add(272)
  ..add(5185)
  ..add(5421);

/// Seeds exercised across 30-step chained unhinted (`[withoutEdit]`) runs,
/// covering cross-blank math, list merges, indented-code absorption, HTML
/// containers, CRLF continuations, footnotes, definitions, and definition-list
/// sub-parse headings.
final List<int> _unhinted30ChainSeeds = List<int>.generate(32, (int i) => i + 1)
  ..add(220)
  ..add(272)
  ..add(5185)
  ..add(5421);

final class _CorpusPools {
  const _CorpusPools({
    required this.coreAndReviewDocs,
    required this.extensionAndStreamingDocs,
    required this.specDocs,
  });

  final List<String> coreAndReviewDocs;
  final List<String> extensionAndStreamingDocs;
  final List<String> specDocs;
}

Map<String, Object?> _readJsonMap(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

List<Object?> _readJsonList(String path) =>
    jsonDecode(File(path).readAsStringSync()) as List<Object?>;

_CorpusPools _loadCorpusPools() {
  final String root = corpusRoot;

  // 1. Streaming incremental_edits.json + llm_response_chunks.json.
  final Map<String, Object?> editsJson = _readJsonMap(
    '$root/streaming/incremental_edits.json',
  );
  final List<Object?> rawSequences = editsJson['sequences'] as List<Object?>;
  final List<String> incrementalSources = <String>[
    for (final Object? s in rawSequences)
      (s as Map<String, Object?>)['initialSource'] as String,
  ];

  final Map<String, Object?> chunksJson = _readJsonMap(
    '$root/streaming/llm_response_chunks.json',
  );
  final List<Object?> rawScenarios = chunksJson['scenarios'] as List<Object?>;
  final List<String> streamingSources = <String>[
    for (final Object? sc in rawScenarios)
      ((sc as Map<String, Object?>)['chunks'] as List<Object?>)
          .cast<String>()
          .join(),
  ];

  // 2. Extension fixtures under corpus/extensions/.
  const List<String> extensionFiles = <String>[
    'alerts.md',
    'definition_lists.md',
    'footnotes.md',
    'formatting.md',
    'frontmatter.md',
    'heading_slugs.md',
    'html_blocks.md',
    'math.md',
    'math_syntaxes.md',
  ];
  final List<String> extensionSources = <String>[
    for (final String name in extensionFiles)
      File('$root/extensions/$name').readAsStringSync(),
  ];

  // 3. CommonMark 0.31.2 + GFM 0.29.0 spec & extension fixtures.
  final List<Object?> cmJson = _readJsonList(
    '$root/spec/commonmark_0.31.2.json',
  );
  final List<String> specDocs = <String>[
    for (final Object? item in cmJson)
      (item as Map<String, Object?>)['markdown'] as String,
    ..._extractCmarkTxtExamples('$root/spec/gfm_0.29.0_spec.txt'),
    ..._extractCmarkTxtExamples('$root/spec/gfm_0.29.0_extensions.txt'),
  ];

  return _CorpusPools(
    coreAndReviewDocs: <String>[
      ..._reviewBaseDocuments,
      ...incrementalSources.take(8),
    ],
    extensionAndStreamingDocs: <String>[
      ...extensionSources,
      ...streamingSources,
      ...incrementalSources.skip(8),
    ],
    specDocs: specDocs,
  );
}

List<String> _extractCmarkTxtExamples(String path) {
  final List<String> lines = File(path).readAsLinesSync();
  final RegExp fenceOpen = RegExp(r'^`{32} example(?:\s+(.*))?$');
  final RegExp fenceClose = RegExp(r'^`{32}$');
  final List<String> examples = <String>[];

  for (int i = 0; i < lines.length; i++) {
    final RegExpMatch? match = fenceOpen.firstMatch(lines[i]);
    if (match == null) {
      continue;
    }
    final String tag = (match.group(1) ?? '').trim();
    final List<String> mdLines = <String>[];
    i++;
    while (i < lines.length && lines[i] != '.') {
      mdLines.add(lines[i].replaceAll('\u2192', '\t'));
      i++;
    }
    i++;
    while (i < lines.length && !fenceClose.hasMatch(lines[i])) {
      i++;
    }
    if (tag != 'disabled') {
      examples.add('${mdLines.join('\n')}\n');
    }
  }
  return examples;
}

int _clampSafeUtf16Offset(String s, int offset) {
  final int clamped = offset.clamp(0, s.length);
  if (clamped > 0 && clamped < s.length) {
    final int prev = s.codeUnitAt(clamped - 1);
    final int curr = s.codeUnitAt(clamped);
    if ((prev & 0xFC00) == 0xD800 && (curr & 0xFC00) == 0xDC00) {
      return clamped - 1;
    }
  }
  return clamped;
}

List<(int, int)> _nonBlankLines(String text) {
  final List<(int, int)> out = <(int, int)>[];
  int start = 0;
  final int len = text.length;
  while (start < len) {
    int nl = text.indexOf('\n', start);
    if (nl == -1) {
      nl = len;
    }
    int end = nl;
    if (end > start && text.codeUnitAt(end - 1) == 0x0D) {
      end--;
    }
    if (text.substring(start, end).trim().isNotEmpty) {
      out.add((start, end));
    }
    start = nl + 1;
  }
  return out;
}

/// Inserts at or deletes from the first lines of [source], before, inside,
/// or after any frontmatter.
_GeneratedEdit _generateDocumentStartEdit(int pick, String source) {
  final List<int> lineEnds = <int>[];
  int cursor = 0;
  while (lineEnds.length < 3 && cursor < source.length) {
    final int nl = source.indexOf('\n', cursor);
    if (nl < 0) {
      break;
    }
    lineEnds.add(nl + 1);
    cursor = nl + 1;
  }
  final int kind = pick % 4;
  if (kind == 0 || lineEnds.isEmpty) {
    final String ins =
        _documentStartInsertions[(pick >> 2) % _documentStartInsertions.length];
    return (
      nextSource: '$ins$source',
      edit: MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 0,
        newEndOffset: ins.length,
      ),
      description: 'insert-at-start',
    );
  }
  final int line = (pick >> 2) % lineEnds.length;
  final int lineStart = line == 0 ? 0 : lineEnds[line - 1];
  final int lineEnd = lineEnds[line];
  if (kind == 1) {
    return (
      nextSource:
          '${source.substring(0, lineStart)}${source.substring(lineEnd)}',
      edit: MarkdownTextEdit(
        startOffset: lineStart,
        oldEndOffset: lineEnd,
        newEndOffset: lineStart,
      ),
      description: 'delete-start-line[$line]',
    );
  }
  if (kind == 2) {
    return (
      nextSource: source.substring(1),
      edit: const MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: 1,
        newEndOffset: 0,
      ),
      description: 'delete-first-char',
    );
  }
  final String ins = _nearStartLines[(pick >> 4) % _nearStartLines.length];
  return (
    nextSource:
        '${source.substring(0, lineEnd)}$ins${source.substring(lineEnd)}',
    edit: MarkdownTextEdit(
      startOffset: lineEnd,
      oldEndOffset: lineEnd,
      newEndOffset: lineEnd + ins.length,
    ),
    description: 'insert-after-start-line[$line]',
  );
}

_GeneratedEdit _generateEdit(_ParkMillerRng rng, String source) {
  final int action = rng.nextInt(4);
  final int s4 = rng.nextRaw();

  if (action == 3 && source.isNotEmpty) {
    return _generateDocumentStartEdit(s4, source);
  }

  if (action == 0) {
    final List<(int, int)> matches = <(int, int)>[];
    for (final String token in _structuralDeletables) {
      int pos = 0;
      while (pos <= source.length - token.length) {
        final int idx = source.indexOf(token, pos);
        if (idx == -1) {
          break;
        }
        matches.add((idx, idx + token.length));
        pos = idx + 1;
      }
    }
    if (matches.isNotEmpty) {
      final (int start, int end) = matches[s4 % matches.length];
      final String next =
          '${source.substring(0, start)}${source.substring(end)}';
      return (
        nextSource: next,
        edit: MarkdownTextEdit(
          startOffset: start,
          oldEndOffset: end,
          newEndOffset: start,
        ),
        description: 'delete-structural[$start..$end)',
      );
    }
    if (source.isEmpty) {
      const String ins = '# Seed\n\nBody.\n';
      return (
        nextSource: ins,
        edit: const MarkdownTextEdit(
          startOffset: 0,
          oldEndOffset: 0,
          newEndOffset: ins.length,
        ),
        description: 'insert-into-empty',
      );
    }
    final int a = _clampSafeUtf16Offset(source, s4 % source.length);
    final int maxDel = (source.length - a).clamp(1, 16);
    final int b = _clampSafeUtf16Offset(
      source,
      a + 1 + ((s4 ~/ (source.length + 1)) % maxDel),
    );
    final int start = a <= b ? a : b;
    final int end = a <= b ? b : a;
    final String next = '${source.substring(0, start)}${source.substring(end)}';
    return (
      nextSource: next,
      edit: MarkdownTextEdit(
        startOffset: start,
        oldEndOffset: end,
        newEndOffset: start,
      ),
      description: 'delete-span[$start..$end)',
    );
  }

  final List<(int, int)> lines = _nonBlankLines(source);
  if (action == 1 && lines.isNotEmpty) {
    final int targetIdx = s4 % lines.length;
    final int fragIdx = (s4 ~/ lines.length) % _continuationFragments.length;
    final (_, int lineEnd) = lines[targetIdx];
    final String frag = _continuationFragments[fragIdx];
    final String next =
        '${source.substring(0, lineEnd)}$frag${source.substring(lineEnd)}';
    return (
      nextSource: next,
      edit: MarkdownTextEdit(
        startOffset: lineEnd,
        oldEndOffset: lineEnd,
        newEndOffset: lineEnd + frag.length,
      ),
      description: 'append-line[$targetIdx]+frag[$fragIdx]',
    );
  }

  if (lines.isNotEmpty) {
    final int targetIdx = s4 % lines.length;
    final int fragIdx = (s4 ~/ lines.length) % _replacementFragments.length;
    final (int lineStart, int lineEnd) = lines[targetIdx];
    final String frag = _replacementFragments[fragIdx];
    final String next =
        '${source.substring(0, lineStart)}$frag${source.substring(lineEnd)}';
    return (
      nextSource: next,
      edit: MarkdownTextEdit(
        startOffset: lineStart,
        oldEndOffset: lineEnd,
        newEndOffset: lineStart + frag.length,
      ),
      description: 'replace-line[$targetIdx]->frag[$fragIdx]',
    );
  }

  final String frag = _replacementFragments[s4 % _replacementFragments.length];
  final int pos = _clampSafeUtf16Offset(source, s4 % (source.length + 1));
  final String next =
      '${source.substring(0, pos)}$frag${source.substring(pos)}';
  return (
    nextSource: next,
    edit: MarkdownTextEdit(
      startOffset: pos,
      oldEndOffset: pos,
      newEndOffset: pos + frag.length,
    ),
    description: 'insert-at[$pos]',
  );
}

String _pickInitialDocument(_ParkMillerRng rng, _CorpusPools pools) {
  final int bucket = rng.nextInt(4);
  final List<String> extDocs = pools.extensionAndStreamingDocs;
  if (bucket == 0) {
    return pools.coreAndReviewDocs[rng.nextInt(pools.coreAndReviewDocs.length)];
  }
  if (bucket == 1) {
    return extDocs[rng.nextInt(extDocs.length)];
  }
  if (bucket == 2) {
    return pools.specDocs[rng.nextInt(pools.specDocs.length)];
  }
  final String a = pools.specDocs[rng.nextInt(pools.specDocs.length)];
  final String b = extDocs[rng.nextInt(extDocs.length)];
  final String c = pools.specDocs[rng.nextInt(pools.specDocs.length)];
  return '$a\n\n$b\n\n$c';
}

/// The name of the preset whose seeds start from a showcase document.
const String _showcasePresetName = 'showcase';

/// A seed's initial document under the preset named [presetName]: one of
/// [showcaseSources] under the showcase preset, [_pickInitialDocument]'s
/// corpus pick under every other.
String _pickPresetDocument(
  String presetName,
  _ParkMillerRng rng,
  _CorpusPools pools,
  List<String> showcaseSources,
) => presetName == _showcasePresetName
    ? showcaseSources[rng.nextInt(showcaseSources.length)]
    : _pickInitialDocument(rng, pools);

/// Small documents whose expanded reference bytes, inline tokens, and block
/// counts sit near the tight budgets in [_budgetPresets], so seeded edits
/// cross each budget in both directions on the incremental path itself.
const List<String> _budgetBaseDocuments = <String>[
  // 0: Seven 46-byte reference expansions across a heading, a figure, and a
  // details block (starts over maxOutputBytes 230).
  '[x]: https://example.com/01234567890123456789012345\n[y]: https://e.c\n\n# Head [x]\n\nPara one [x].\n\n<figure>\n\nFig body [x]\n\n<figcaption>Cap [x]</figcaption>\n\n</figure>\n\nPara two.\n\n<details>\n<summary>Sum [x]</summary>\n\nDetail body [x]\n</details>\n\nTail [x].\n',
  // 1: Figure and details containers citing footnotes ahead of their
  // definitions, under every budget.
  '[x]: https://example.com/01234567890123456789012345\n\n<figure>\n\nBody [x] [^1]\n\n<figcaption>Cap [x] [^2]</figcaption>\n\n</figure>\n\n<details>\n<summary>Sum [x] [^2]</summary>\n\nInner [x]\n</details>\n\nTail [x]\n\n[^1]: One [x].\n[^2]: Two.\n',
  // 2: Emphasis-dense prose near maxTokens 40.
  '# Title *a*\n\nSome *em* and **strong** with `code` here.\n\n- item _one_\n- item **two**\n\n> quote `q` *z*\n\nLast ~~del~~ para.\n',
  // 3: Fifteen short blocks, one below maxBlocks 16.
  '# A\n\nB\n\n- c\n- d\n- e\n\n> f\n\nG\n\nH\n\n---\n\nI\n',
  // 4: Reference expansions without footnotes, two below maxOutputBytes 230.
  '[x]: https://example.com/01234567890123456789012345\n[y]: https://e.c\n\nOne [x].\n\nTwo [x].\n\n- Three [x]\n\nFour.\n',
  // 5: Twelve paragraphs citing a long and a short reference, for
  // same-length edits that change only the expanded bytes.
  '[x]: https://example.com/0123456789012345678901234567890123456789\n[y]: https://e.c\n\nP0 [x] text\n\nP1 [x] text\n\nP2 [x] text\n\nP3 [x] text\n\nP4 [x] text\n\nP5 [x] text\n\nP6 [x] text\n\nP7 [x] text\n\nP8 [x] text\n\nP9 [x] text\n\nP10 [x] text\n\nP11 [x] text\n',
];

/// Fragments that add reference expansions, inline tokens, or blocks (and
/// figure and details containers citing footnotes) when inserted.
const List<String> _budgetFragments = <String>[
  'More [x] and [x].',
  '*a* **b** `c` _d_ [x]',
  '- one\n- two\n- three',
  '# Heading [x]',
  '<figure>\n\nFig [x] [^1]\n\n<figcaption>Cap [x] [^2]</figcaption>\n\n</figure>',
  '<details>\n<summary>Sum [x] [^2]</summary>\n\nBody [x] [^1]\n</details>',
  '[^1]: Note [x].',
  '> quote [x] *q*',
  'Plain.',
];

const List<(String, MarkdownOptions)> _budgetPresets =
    <(String, MarkdownOptions)>[
      (
        'maxOutputBytes230',
        MarkdownOptions(budgets: MarkdownBudgets(maxOutputBytes: 230)),
      ),
      ('maxTokens40', MarkdownOptions(budgets: MarkdownBudgets(maxTokens: 40))),
      ('maxBlocks16', MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: 16))),
    ];

/// Same-length substitutions that change only the expanded bytes, the
/// nested block count, or the inline tokens of one block, so the shifted
/// boundary records keep their offsets, lines, and block indexes and differ
/// only in budget use.
const List<(String, String)> _sameLengthSwaps = <(String, String)>[
  ('[x]', '[y]'),
  ('[y]', '[x]'),
  ('text', '*e*t'),
  ('*e*t', 'text'),
  ('Plain.', '> Pla.'),
  ('Para', '> ra'),
];

/// Deletes a line, duplicates a line as its own block, replaces a line with a
/// [_budgetFragments] entry, inserts one as a new block, or applies a
/// [_sameLengthSwaps] substitution, so a chain of edits both reaches and
/// leaves each budget.
_GeneratedEdit _generateBudgetEdit(_ParkMillerRng rng, String source) {
  final List<(int, int)> lines = _nonBlankLines(source);
  final int action = rng.nextInt(5);
  final int pick = rng.nextRaw();
  if (action == 4) {
    for (int k = 0; k < _sameLengthSwaps.length; k++) {
      final (String from, String to) =
          _sameLengthSwaps[(pick + k) % _sameLengthSwaps.length];
      final List<int> hits = <int>[];
      for (
        int at = source.indexOf(from);
        at >= 0;
        at = source.indexOf(from, at + 1)
      ) {
        hits.add(at);
      }
      if (hits.isEmpty) {
        continue;
      }
      final int at = hits[(pick >> 3) % hits.length];
      return (
        nextSource:
            '${source.substring(0, at)}$to${source.substring(at + from.length)}',
        edit: MarkdownTextEdit(
          startOffset: at,
          oldEndOffset: at + from.length,
          newEndOffset: at + to.length,
        ),
        description: 'swap[$from->$to]@$at',
      );
    }
  }
  final String frag = _budgetFragments[(pick >> 4) % _budgetFragments.length];
  if (lines.isEmpty) {
    final String next = '$frag\n';
    return (
      nextSource: next,
      edit: MarkdownTextEdit(
        startOffset: 0,
        oldEndOffset: source.length,
        newEndOffset: next.length,
      ),
      description: 'reset->frag',
    );
  }
  final (int lineStart, int lineEnd) = lines[pick % lines.length];
  final int lineIdx = pick % lines.length;
  if (action == 0) {
    final int end = lineEnd < source.length ? lineEnd + 1 : lineEnd;
    return (
      nextSource: '${source.substring(0, lineStart)}${source.substring(end)}',
      edit: MarkdownTextEdit(
        startOffset: lineStart,
        oldEndOffset: end,
        newEndOffset: lineStart,
      ),
      description: 'delete-line[$lineIdx]',
    );
  }
  final String inserted = action == 1
      ? '\n\n${source.substring(lineStart, lineEnd)}'
      : '\n\n$frag';
  if (action == 3) {
    return (
      nextSource:
          '${source.substring(0, lineStart)}$frag${source.substring(lineEnd)}',
      edit: MarkdownTextEdit(
        startOffset: lineStart,
        oldEndOffset: lineEnd,
        newEndOffset: lineStart + frag.length,
      ),
      description: 'replace-line[$lineIdx]',
    );
  }
  return (
    nextSource:
        '${source.substring(0, lineEnd)}$inserted${source.substring(lineEnd)}',
    edit: MarkdownTextEdit(
      startOffset: lineEnd,
      oldEndOffset: lineEnd,
      newEndOffset: lineEnd + inserted.length,
    ),
    description: action == 1
        ? 'duplicate-line[$lineIdx]'
        : 'insert-after-line[$lineIdx]',
  );
}

void _collectAllBlockIds(MarkdownDocument doc, List<String> idsOut) {
  final Set<Object> citedDefs = Set<Object>.identity();

  void walk(MarkdownBlockNode block) {
    idsOut.add(block.blockId);
    switch (block) {
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
        break;
      case BlockQuoteNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case AlertNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case ListNode():
        for (final ListItemNode item in block.items) {
          walk(item);
        }
      case ListItemNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case DetailsBlockNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case AlignedBlockNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case FigureBlockNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case DefinitionListNode():
        for (final DefinitionGroup g in block.groups) {
          for (final List<MarkdownBlockNode> def in g.definitions) {
            for (final MarkdownBlockNode c in def) {
              walk(c);
            }
          }
        }
      case FootnoteDefinitionNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode d in block.definitions) {
          citedDefs.add(d);
          walk(d);
        }
    }
  }

  for (final MarkdownBlockNode b in doc.blocks) {
    walk(b);
  }
  for (final FootnoteDefinitionNode fn in doc.footnotes) {
    if (fn.index == 0 && !citedDefs.contains(fn)) {
      walk(fn);
    }
  }
}

String _singleLine(Object? value, {int maxChars = 140}) {
  final String escaped = '$value'
      .replaceAll('\r', r'\r')
      .replaceAll('\n', r'\n');
  if (escaped.length <= maxChars) {
    return escaped;
  }
  return '${escaped.substring(0, maxChars)}...';
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (final MapEntry<K, V> entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}

String? _firstBlockListMismatch(
  List<MarkdownBlockNode> actual,
  List<MarkdownBlockNode> expected,
  String pathPrefix,
) {
  if (actual.length != expected.length) {
    return '$pathPrefix.length=${actual.length} expected=${expected.length}';
  }
  for (int i = 0; i < expected.length; i++) {
    final MarkdownBlockNode a = actual[i];
    final MarkdownBlockNode e = expected[i];
    final String loc = '$pathPrefix[$i]';
    if (a.runtimeType != e.runtimeType) {
      return '$loc.runtimeType=${a.runtimeType} expected=${e.runtimeType}';
    }
    if (a.span != e.span) {
      return '$loc.span=${a.span} expected=${e.span}';
    }
    if (!blockContentEquals(a, e)) {
      return '$loc.content mismatch (${a.runtimeType})';
    }
    if (a is HeadingNode && e is HeadingNode) {
      if (a.slug != e.slug) {
        return '$loc.slug=${_singleLine(a.slug)} expected=${_singleLine(e.slug)}';
      }
      if (a.text != e.text) {
        return '$loc.text=${_singleLine(a.text)} expected=${_singleLine(e.text)}';
      }
    } else if (a is CodeBlockNode && e is CodeBlockNode) {
      if (a.codeUnitOffset != e.codeUnitOffset) {
        return '$loc.codeUnitOffset=${a.codeUnitOffset} expected=${e.codeUnitOffset}';
      }
    } else if (a is ListNode && e is ListNode) {
      if (a.items.length != e.items.length) {
        return '$loc.items.length=${a.items.length} expected=${e.items.length}';
      }
      for (int j = 0; j < e.items.length; j++) {
        final ListItemNode aItem = a.items[j];
        final ListItemNode eItem = e.items[j];
        final String itemLoc = '$loc.items[$j]';
        if (aItem.span != eItem.span) {
          return '$itemLoc.span=${aItem.span} expected=${eItem.span}';
        }
        final String? childDiff = _firstBlockListMismatch(
          aItem.children,
          eItem.children,
          '$itemLoc.children',
        );
        if (childDiff != null) {
          return childDiff;
        }
      }
    } else if (a is ListItemNode && e is ListItemNode) {
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is BlockQuoteNode && e is BlockQuoteNode) {
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is AlertNode && e is AlertNode) {
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is DetailsBlockNode && e is DetailsBlockNode) {
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is AlignedBlockNode && e is AlignedBlockNode) {
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is FigureBlockNode && e is FigureBlockNode) {
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is DefinitionListNode && e is DefinitionListNode) {
      if (a.groups.length != e.groups.length) {
        return '$loc.groups.length=${a.groups.length} expected=${e.groups.length}';
      }
      for (int g = 0; g < e.groups.length; g++) {
        final DefinitionGroup aGroup = a.groups[g];
        final DefinitionGroup eGroup = e.groups[g];
        final String groupLoc = '$loc.groups[$g]';
        if (aGroup.span != eGroup.span) {
          return '$groupLoc.span=${aGroup.span} expected=${eGroup.span}';
        }
        if (aGroup.definitions.length != eGroup.definitions.length) {
          return '$groupLoc.defs.length=${aGroup.definitions.length} expected=${eGroup.definitions.length}';
        }
        for (int d = 0; d < eGroup.definitions.length; d++) {
          final String? defDiff = _firstBlockListMismatch(
            aGroup.definitions[d],
            eGroup.definitions[d],
            '$groupLoc.defs[$d]',
          );
          if (defDiff != null) {
            return defDiff;
          }
        }
      }
    } else if (a is FootnoteDefinitionNode && e is FootnoteDefinitionNode) {
      if (a.label != e.label) {
        return '$loc.label=${_singleLine(a.label)} expected=${_singleLine(e.label)}';
      }
      if (a.index != e.index) {
        return '$loc.index=${a.index} expected=${e.index}';
      }
      if (a.referenceCount != e.referenceCount) {
        return '$loc.referenceCount=${a.referenceCount} expected=${e.referenceCount}';
      }
      final String? childDiff = _firstBlockListMismatch(
        a.children,
        e.children,
        '$loc.children',
      );
      if (childDiff != null) {
        return childDiff;
      }
    } else if (a is FootnoteSectionNode && e is FootnoteSectionNode) {
      if (a.definitions.length != e.definitions.length) {
        return '$loc.defs.length=${a.definitions.length} expected=${e.definitions.length}';
      }
      for (int j = 0; j < e.definitions.length; j++) {
        final FootnoteDefinitionNode aDef = a.definitions[j];
        final FootnoteDefinitionNode eDef = e.definitions[j];
        final String defLoc = '$loc.defs[$j]';
        if (aDef.label != eDef.label) {
          return '$defLoc.label=${_singleLine(aDef.label)} expected=${_singleLine(eDef.label)}';
        }
        if (aDef.index != eDef.index) {
          return '$defLoc.index=${aDef.index} expected=${eDef.index}';
        }
        if (aDef.referenceCount != eDef.referenceCount) {
          return '$defLoc.referenceCount=${aDef.referenceCount} expected=${eDef.referenceCount}';
        }
        if (aDef.span != eDef.span) {
          return '$defLoc.span=${aDef.span} expected=${eDef.span}';
        }
        final String? childDiff = _firstBlockListMismatch(
          aDef.children,
          eDef.children,
          '$defLoc.children',
        );
        if (childDiff != null) {
          return childDiff;
        }
      }
    }
  }
  return null;
}

String? _firstFootnoteListMismatch(
  List<FootnoteDefinitionNode> actual,
  List<FootnoteDefinitionNode> expected,
) {
  if (actual.length != expected.length) {
    return 'footnotes.length=${actual.length} expected=${expected.length}';
  }
  for (int i = 0; i < expected.length; i++) {
    final FootnoteDefinitionNode incFn = actual[i];
    final FootnoteDefinitionNode fullFn = expected[i];
    if (incFn.label != fullFn.label) {
      return 'fn[$i].label=${_singleLine(incFn.label)} expected=${_singleLine(fullFn.label)}';
    }
    if (incFn.index != fullFn.index) {
      return 'fn[$i].index=${incFn.index} expected=${fullFn.index}';
    }
    if (incFn.referenceCount != fullFn.referenceCount) {
      return 'fn[$i].referenceCount=${incFn.referenceCount} expected=${fullFn.referenceCount}';
    }
    if (incFn.span != fullFn.span) {
      return 'fn[$i].span=${incFn.span} expected=${fullFn.span}';
    }
    final String? childDiff = _firstBlockListMismatch(
      incFn.children,
      fullFn.children,
      'fn[$i].children',
    );
    if (childDiff != null) {
      return childDiff;
    }
  }
  return null;
}

/// The block children of [block] in document order (list items, definition
/// bodies, and footnote section definitions included).
List<MarkdownBlockNode> _childBlocks(MarkdownBlockNode block) {
  return switch (block) {
    BlockQuoteNode() => block.children,
    AlertNode() => block.children,
    ListNode() => block.items,
    ListItemNode() => block.children,
    DetailsBlockNode() => block.children,
    AlignedBlockNode() => block.children,
    FigureBlockNode() => block.children,
    FootnoteDefinitionNode() => block.children,
    FootnoteSectionNode() => block.definitions,
    DefinitionListNode() => <MarkdownBlockNode>[
      for (final DefinitionGroup g in block.groups)
        for (final List<MarkdownBlockNode> def in g.definitions) ...def,
    ],
    _ => const <MarkdownBlockNode>[],
  };
}

/// Records a failure for every block of [incrementalDoc] whose
/// `contentIdentity` is `identical` to that of a block of [previousDoc] whose
/// content differs from the full parse's block at the same position.
///
/// Two blocks share a `contentIdentity` only when their content is equal, so
/// a carried identity is wrong whenever the block it came from differs from
/// what the full parse produces there.
void _collectCarriedIdentityFailures(
  MarkdownDocument previousDoc,
  MarkdownDocument incrementalDoc,
  MarkdownDocument fullDoc,
  void Function(String getter, String detail) record,
) {
  final Map<Object, MarkdownBlockNode> previousByIdentity =
      Map<Object, MarkdownBlockNode>.identity();
  void index(MarkdownBlockNode block) {
    previousByIdentity[block.contentIdentity] = block;
    for (final MarkdownBlockNode child in _childBlocks(block)) {
      index(child);
    }
  }

  for (final MarkdownBlockNode block in previousDoc.blocks) {
    index(block);
  }
  for (final FootnoteDefinitionNode fn in previousDoc.footnotes) {
    index(fn);
  }

  void compare(
    List<MarkdownBlockNode> actual,
    List<MarkdownBlockNode> expected,
    String path,
  ) {
    if (actual.length != expected.length) {
      return;
    }
    for (int i = 0; i < actual.length; i++) {
      final MarkdownBlockNode a = actual[i];
      final MarkdownBlockNode e = expected[i];
      final String loc = '$path[$i]';
      final MarkdownBlockNode? source = previousByIdentity[a.contentIdentity];
      if (source != null && !blockContentEqualsNoHash(source, e)) {
        record(
          'contentIdentity',
          '$loc (${a.runtimeType}) shares the identity of previous '
              '${source.blockId} whose content differs from the full parse',
        );
      }
      if (a.runtimeType == e.runtimeType) {
        compare(_childBlocks(a), _childBlocks(e), '$loc.children');
      }
    }
  }

  compare(incrementalDoc.blocks, fullDoc.blocks, 'blocks');
  compare(incrementalDoc.footnotes, fullDoc.footnotes, 'footnotes');
}

/// Records a failure when [incrementalDoc]'s stored budget totals differ
/// from [fullDoc]'s, and one per field of every boundary record whose
/// line, block index, or budget use differs from the full parse's record at
/// the same offset.
///
/// Incremental edits keep the totals exact by subtracting the replaced
/// blocks' records, so any drift shows up as a mismatch here.
void _collectBudgetAccountingFailures(
  MarkdownDocument incrementalDoc,
  MarkdownDocument fullDoc,
  void Function(String getter, String detail) record,
) {
  final List<(String, int, int)> totals = <(String, int, int)>[
    (
      'blocks',
      documentTotalBlockCount(incrementalDoc),
      documentTotalBlockCount(fullDoc),
    ),
    (
      'tokens',
      documentInlineTokenCount(incrementalDoc),
      documentInlineTokenCount(fullDoc),
    ),
    (
      'expandedBytes',
      documentExpandedOutputBytes(incrementalDoc),
      documentExpandedOutputBytes(fullDoc),
    ),
  ];
  for (final (String name, int actual, int expected) in totals) {
    if (actual != expected) {
      record('budgetTotals', '$name actual=$actual expected=$expected');
    }
  }
  final ResumableBoundaryTable? inc = cachedResumableBoundaries(incrementalDoc);
  final ResumableBoundaryTable? full = cachedResumableBoundaries(fullDoc);
  if (inc == null || full == null) {
    return;
  }
  for (int i = 0; i < inc.length; i++) {
    final int offset = inc.offsetAt(i);
    final int j = full.firstAtOrAfter(0, offset);
    if (j >= full.length || full.offsetAt(j) != offset) {
      continue;
    }
    final List<(String, int, int)> fields = <(String, int, int)>[
      ('line', inc.lineAt(i), full.lineAt(j)),
      ('blockIndex', inc.blockIndexAt(i), full.blockIndexAt(j)),
      ('blocksBefore', inc.blocksBeforeAt(i), full.blocksBeforeAt(j)),
      ('tokensBefore', inc.tokensBeforeAt(i), full.tokensBeforeAt(j)),
      (
        'expandedBytesBefore',
        inc.expandedBytesBeforeAt(i),
        full.expandedBytesBeforeAt(j),
      ),
    ];
    for (final (String name, int actual, int expected) in fields) {
      if (actual != expected) {
        record(
          'boundaryRecords',
          'record[$i] offset=$offset $name actual=$actual expected=$expected',
        );
      }
    }
  }
}

/// Appends one single-line failure entry per diverging getter between
/// [incrementalDoc] and [fullDoc] without throwing early, so a generator run
/// collects every failing `(seed, step, getter)` across the entire seed range.
///
/// With [previousDoc], also checks that every `contentIdentity` carried from
/// [previousDoc] still names content equal to the full parse's.
void _collectDifferentialFailures(
  MarkdownDocument incrementalDoc,
  MarkdownDocument fullDoc, {
  required String contextLabel,
  required List<String> failuresOut,
  MarkdownDocument? previousDoc,
}) {
  void record(String getter, String detail) {
    failuresOut.add('$contextLabel getter=$getter $detail');
  }

  if (previousDoc != null) {
    _collectCarriedIdentityFailures(
      previousDoc,
      incrementalDoc,
      fullDoc,
      record,
    );
  }

  if (incrementalDoc.source != fullDoc.source) {
    record(
      'source',
      'actual.len=${incrementalDoc.source.length} expected.len=${fullDoc.source.length}',
    );
  }
  if (incrementalDoc.options != fullDoc.options) {
    record('options', 'options mismatch');
  }
  if (incrementalDoc.isEmpty != fullDoc.isEmpty) {
    record(
      'isEmpty',
      'actual=${incrementalDoc.isEmpty} expected=${fullDoc.isEmpty}',
    );
  }
  if (incrementalDoc.frontmatter != fullDoc.frontmatter) {
    record(
      'frontmatter',
      'actual=${_singleLine(incrementalDoc.frontmatter)} expected=${_singleLine(fullDoc.frontmatter)}',
    );
  }
  for (final (String which, MarkdownDocument doc)
      in <(String, MarkdownDocument)>[
        ('incremental', incrementalDoc),
        ('full', fullDoc),
      ]) {
    final List<MarkdownOutlineItem> oracle = referenceOutline(
      doc.blocks,
      options: doc.options,
    );
    if (!_listEquals(doc.outline, oracle) ||
        !_listEquals(
          collectOutlineFromBlocks(doc.blocks, options: doc.options),
          oracle,
        )) {
      record(
        'outlineOracle',
        '$which actual=${_singleLine(doc.outline)} expected=${_singleLine(oracle)}',
      );
    }
  }
  if (!_listEquals(incrementalDoc.outline, fullDoc.outline)) {
    record(
      'outline',
      'actual=${_singleLine(incrementalDoc.outline)} expected=${_singleLine(fullDoc.outline)}',
    );
  }
  if (!_listEquals(
    incrementalDoc.remoteImageAddresses,
    fullDoc.remoteImageAddresses,
  )) {
    record(
      'remoteImageAddresses',
      'actual=${_singleLine(incrementalDoc.remoteImageAddresses)} expected=${_singleLine(fullDoc.remoteImageAddresses)}',
    );
  }
  if (!_mapEquals(incrementalDoc.linkDefinitions, fullDoc.linkDefinitions)) {
    record(
      'linkDefinitions',
      'actual=${_singleLine(incrementalDoc.linkDefinitions)} expected=${_singleLine(fullDoc.linkDefinitions)}',
    );
  }
  if (!_mapEquals(incrementalDoc.abbreviations, fullDoc.abbreviations)) {
    record(
      'abbreviations',
      'actual=${_singleLine(incrementalDoc.abbreviations)} expected=${_singleLine(fullDoc.abbreviations)}',
    );
  }
  if (!_listEquals(
    incrementalDoc.undefinedFootnoteReferences,
    fullDoc.undefinedFootnoteReferences,
  )) {
    record(
      'undefinedFootnoteReferences',
      'actual=${_singleLine(incrementalDoc.undefinedFootnoteReferences)} expected=${_singleLine(fullDoc.undefinedFootnoteReferences)}',
    );
  }
  final String? fnDiff = _firstFootnoteListMismatch(
    incrementalDoc.footnotes,
    fullDoc.footnotes,
  );
  if (fnDiff != null) {
    record('footnotes', fnDiff);
  }
  final String? blockDiff = _firstBlockListMismatch(
    incrementalDoc.blocks,
    fullDoc.blocks,
    'blocks',
  );
  if (blockDiff != null) {
    record('blocks', blockDiff);
  }
  final String incHtml = incrementalDoc.toHtml();
  final String fullHtml = fullDoc.toHtml();
  if (incHtml != fullHtml) {
    record(
      'toHtml',
      'actual=${_singleLine(incHtml)} expected=${_singleLine(fullHtml)}',
    );
  }
  final String incText = incrementalDoc.toPlainText();
  final String fullText = fullDoc.toPlainText();
  if (incText != fullText) {
    record(
      'toPlainText',
      'actual=${_singleLine(incText)} expected=${_singleLine(fullText)}',
    );
  }
  if (!equals(
    fullDoc.toJson(),
  ).matches(incrementalDoc.toJson(), <Object?, Object?>{})) {
    record('toJson', 'json payload mismatch');
  }

  _collectBudgetAccountingFailures(incrementalDoc, fullDoc, record);

  final List<String> allIds = <String>[];
  _collectAllBlockIds(incrementalDoc, allIds);
  if (allIds.toSet().length != allIds.length) {
    record('blockIds', 'duplicateIds=${_singleLine(allIds)}');
  }
}

String _extractPresetAndSeedKey(String line) {
  final int stepIdx = line.indexOf(' step=');
  return stepIdx > 0 ? line.substring(0, stepIdx) : line;
}

void main() {
  final _CorpusPools pools = _loadCorpusPools();

  group('Seeded differential incremental generator', () {
    test(
      'failure collector records one single-line entry per seed, step, and diverging getter without stopping early',
      () {
        // Mutation: throw TestFailure on the first mismatch inside _collectDifferentialFailures instead of accumulating all getters and seeds.
        const MarkdownEngine engine = MarkdownEngine();
        final MarkdownDocument fullA = engine.parse('# Alpha\n\nBody A.\n');
        final MarkdownDocument wrongA = engine.parse('Body A.\n');
        final MarkdownDocument fullB = engine.parse(
          '![img](https://example.com/x.png)\n',
        );
        final MarkdownDocument wrongB = engine.parse('Plain.\n');

        final List<String> collected = <String>[];
        _collectDifferentialFailures(
          wrongA,
          fullA,
          contextLabel: 'preset=default seed=101 step=0 (synthetic) [withEdit]',
          failuresOut: collected,
        );
        _collectDifferentialFailures(
          wrongB,
          fullB,
          contextLabel: 'preset=default seed=202 step=2 (synthetic) [withEdit]',
          failuresOut: collected,
        );

        expect(collected.length, greaterThanOrEqualTo(6));
        for (final String entry in collected) {
          expect(entry.contains('\n'), isFalse);
          expect(entry.contains('\r'), isFalse);
        }
        expect(
          collected.any(
            (String s) =>
                s.contains('seed=101 step=0') && s.contains('getter=outline'),
          ),
          isTrue,
        );
        expect(
          collected.any(
            (String s) =>
                s.contains('seed=202 step=2') &&
                s.contains('getter=remoteImageAddresses'),
          ),
          isTrue,
        );
        final Set<String> seedKeys = <String>{
          for (final String s in collected) _extractPresetAndSeedKey(s),
        };
        expect(seedKeys.length, equals(2));
      },
    );

    test(
      'recursive block comparator catches span: SourceSpan.zero and codeUnitOffset mismatches on nested container children',
      () {
        // Mutation: span: SourceSpan.zero on a nested paragraph after a shift must turn the generator red.
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: engine,
        );
        const String v1 =
            '# Intro\n\n> Nested quote paragraph\n\n- List paragraph\n  ```dart\n  x\n  ```\n\nTerm\n: Definition paragraph\n';
        final MarkdownDocument doc0 = engine.parse(v1);
        const String v2 = '# Intro Updated\n\n$v1';
        final IncrementalParseResult shifted = parser.parseIncremental(
          v2,
          previousDocument: doc0,
        );
        final MarkdownDocument fullShifted = engine.parse(v2);

        final List<String> cleanFailures = <String>[];
        _collectDifferentialFailures(
          shifted.document,
          fullShifted,
          contextLabel: 'preset=default seed=303 step=1 (shift)',
          failuresOut: cleanFailures,
        );
        expect(cleanFailures, isEmpty);

        // Corrupt nested blockquote paragraph span to SourceSpan.zero while keeping outer container span intact.
        final BlockQuoteNode fullQuote =
            fullShifted.blocks[2] as BlockQuoteNode;
        final ParagraphNode quotePara =
            fullQuote.children.single as ParagraphNode;
        final BlockQuoteNode zeroSpanQuote = BlockQuoteNode(
          blockId: fullQuote.blockId,
          span: fullQuote.span,
          children: <MarkdownBlockNode>[
            ParagraphNode(
              blockId: quotePara.blockId,
              children: quotePara.children,
              span: SourceSpan.zero,
            ),
          ],
        );
        final MarkdownDocument badQuoteDoc = MarkdownDocument(
          source: fullShifted.source,
          options: fullShifted.options,
          blocks: <MarkdownBlockNode>[
            fullShifted.blocks[0],
            fullShifted.blocks[1],
            zeroSpanQuote,
            fullShifted.blocks[3],
            fullShifted.blocks[4],
          ],
          outline: fullShifted.outline,
        );
        final List<String> quoteFailures = <String>[];
        _collectDifferentialFailures(
          badQuoteDoc,
          fullShifted,
          contextLabel: 'preset=default seed=303 step=1 (quote-zero-span)',
          failuresOut: quoteFailures,
        );
        expect(
          quoteFailures.any(
            (String s) =>
                s.contains('getter=blocks') &&
                s.contains('blocks[2].children[0].span='),
          ),
          isTrue,
        );

        // Corrupt nested list codeUnitOffset and definition-list nested paragraph span.
        final ListNode fullList = fullShifted.blocks[3] as ListNode;
        final ListItemNode fullItem = fullList.items.single;
        final CodeBlockNode fullCode = fullItem.children[1] as CodeBlockNode;
        final ListNode badCodeList = ListNode(
          blockId: fullList.blockId,
          ordered: fullList.ordered,
          start: fullList.start,
          tight: fullList.tight,
          delimiter: fullList.delimiter,
          span: fullList.span,
          items: <ListItemNode>[
            ListItemNode(
              blockId: fullItem.blockId,
              taskState: fullItem.taskState,
              span: fullItem.span,
              children: <MarkdownBlockNode>[
                fullItem.children[0],
                CodeBlockNode(
                  blockId: fullCode.blockId,
                  literal: fullCode.literal,
                  info: fullCode.info,
                  language: fullCode.language,
                  isFenced: fullCode.isFenced,
                  codeUnitOffset: 0,
                  span: fullCode.span,
                ),
              ],
            ),
          ],
        );
        expect(
          _firstBlockListMismatch(
            <MarkdownBlockNode>[badCodeList],
            <MarkdownBlockNode>[fullList],
            'blocks',
          ),
          contains('blocks[0].items[0].children[1].codeUnitOffset=0'),
        );

        final DefinitionListNode fullDefList =
            fullShifted.blocks[4] as DefinitionListNode;
        final DefinitionGroup fullGroup = fullDefList.groups.single;
        final ParagraphNode defPara =
            fullGroup.definitions.single.single as ParagraphNode;
        final DefinitionListNode badDefList = DefinitionListNode(
          blockId: fullDefList.blockId,
          span: fullDefList.span,
          groups: <DefinitionGroup>[
            DefinitionGroup(
              term: fullGroup.term,
              span: fullGroup.span,
              definitions: <List<MarkdownBlockNode>>[
                <MarkdownBlockNode>[
                  ParagraphNode(
                    blockId: defPara.blockId,
                    children: defPara.children,
                    span: SourceSpan.zero,
                  ),
                ],
              ],
            ),
          ],
        );
        expect(
          _firstBlockListMismatch(
            <MarkdownBlockNode>[badDefList],
            <MarkdownBlockNode>[fullDefList],
            'blocks',
          ),
          contains('blocks[0].groups[0].defs[0][0].span='),
        );
      },
    );

    test(
      'incremental parse matches full parse on metadata, HTML, and unique block IDs across seeded corpus edits',
      () {
        // Mutation: drop the idle-state convergence check in block_parser.dart
        // (stopping at the first shifted old boundary without requiring an idle
        // parser state in the new parse) or drop sub-parse heading/definition
        // propagation — collects every failing (seed, step, getter) line and fails.
        // The showcase preset reaches ground the others do not:
        // `rebindMatchedBlock`'s `FigureBlockNode` branch keeping the previous
        // figure's content identity while taking the next figure's children
        // with their fresh ids fails under it alone, on repeated block ids.
        // Keeping that identity with the rebound children passes, as no
        // generated edit changes a figure's children.
        final String? extraSeedsRaw =
            Platform.environment['MARKDOWN_DIFF_SEEDS'];
        final int extraSeedCount = extraSeedsRaw == null
            ? 0
            : (int.tryParse(extraSeedsRaw) ?? 0);
        final List<int> seeds = <int>[
          ..._defaultSeeds,
          for (int s = 1000; s < 1000 + extraSeedCount; s++) s,
        ];

        final List<(String, MarkdownOptions)> presets =
            <(String, MarkdownOptions)>[
              ('default', const MarkdownOptions()),
              ('gfm', const MarkdownOptions.gfm()),
              (
                'github-slugs-normalized-footnotes',
                const MarkdownOptions(
                  headingSlugStyle: MarkdownSlugStyle.github,
                  footnoteLabelMatching:
                      MarkdownFootnoteLabelMatching.normalized,
                ),
              ),
              (
                'mathBoth',
                const MarkdownOptions(mathSyntax: MarkdownMathSyntax.both),
              ),
              (_showcasePresetName, showcaseOptions),
            ];
        final List<String> showcaseSources = <String>[
          for (final (path: _, :MarkdownDocument document)
              in showcaseDocuments())
            document.source,
        ];

        final List<String> failures = <String>[];

        for (final (String presetName, MarkdownOptions options) in presets) {
          final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
          final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
            engine: engine,
          );

          for (final int seed in seeds) {
            final _ParkMillerRng rng = _ParkMillerRng(seed);
            String source = _pickPresetDocument(
              presetName,
              rng,
              pools,
              showcaseSources,
            );
            if (source.length > options.maxInputLength ~/ 2) {
              source = source.substring(
                0,
                _clampSafeUtf16Offset(source, options.maxInputLength ~/ 4),
              );
            }

            MarkdownDocument docWithEdit = engine.parse(source);
            MarkdownDocument docWithoutEdit = docWithEdit;
            if ((seed & 1) == 0) {
              docWithEdit.outline;
              docWithEdit.remoteImageAddresses;
            }

            for (int step = 0; step < 6; step++) {
              final _GeneratedEdit generated = _generateEdit(rng, source);
              if (generated.nextSource.length > options.maxInputLength) {
                continue;
              }
              source = generated.nextSource;
              final String label =
                  'preset=$presetName seed=$seed step=$step (${generated.description})';

              try {
                final MarkdownReparsePlan planWithEdit = parser.plan(
                  docWithEdit,
                  source,
                  edit: generated.edit,
                );
                final MarkdownReparsePlan planWithoutEdit = parser.plan(
                  docWithoutEdit,
                  source,
                );
                if (planWithEdit != MarkdownReparsePlan.incremental &&
                    planWithEdit != MarkdownReparsePlan.full) {
                  failures.add('$label [withEdit] getter=plan unexpected');
                }
                if (planWithoutEdit != MarkdownReparsePlan.incremental &&
                    planWithoutEdit != MarkdownReparsePlan.full) {
                  failures.add('$label [withoutEdit] getter=plan unexpected');
                }

                final IncrementalParseResult incWithEdit = parser
                    .parseIncremental(
                      source,
                      previousDocument: docWithEdit,
                      edit: generated.edit,
                    );
                final IncrementalParseResult incWithoutEdit = parser
                    .parseIncremental(source, previousDocument: docWithoutEdit);
                final MarkdownDocument fullDoc = engine.parse(source);

                _collectDifferentialFailures(
                  incWithEdit.document,
                  fullDoc,
                  contextLabel: '$label [withEdit]',
                  failuresOut: failures,
                  previousDoc: docWithEdit,
                );
                _collectDifferentialFailures(
                  incWithoutEdit.document,
                  fullDoc,
                  contextLabel: '$label [withoutEdit]',
                  failuresOut: failures,
                  previousDoc: docWithoutEdit,
                );

                docWithEdit = incWithEdit.document;
                docWithoutEdit = incWithoutEdit.document;
                if ((seed & 1) == 0) {
                  docWithEdit.outline;
                  docWithEdit.remoteImageAddresses;
                }
              } catch (error) {
                failures.add(
                  '$label getter=exception error=${_singleLine(error)}',
                );
                break;
              }
            }
          }
        }

        if (failures.isNotEmpty) {
          final Set<String> failingSeedKeys = <String>{
            for (final String line in failures) _extractPresetAndSeedKey(line),
          };
          for (final String line in failures) {
            // Print strictly one line per seed, step, and getter.
            // ignore: avoid_print
            print(line);
          }
          fail(
            'Differential generator found ${failures.length} failure(s) '
            'across ${failingSeedKeys.length} seed(s).',
          );
        }
      },
    );

    test(
      '30 chained unhinted edits match full parse on every getter across seeded corpus documents',
      () {
        // Mutation: omit dirty-range CRLF normalization or slice suffix re-shrinking when edit hints are omitted, or drop eager source / normalizedSource caches across 30-step unhinted chains.
        const List<(String, MarkdownOptions)> presets =
            <(String, MarkdownOptions)>[
              ('unhinted30-default', MarkdownOptions()),
              ('unhinted30-gfm', MarkdownOptions.gfm()),
            ];
        final List<String> failures = <String>[];

        for (final (String presetName, MarkdownOptions options) in presets) {
          final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
          final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
            engine: engine,
          );

          for (final int seed in _unhinted30ChainSeeds) {
            final _ParkMillerRng rng = _ParkMillerRng(seed);
            String source = _pickInitialDocument(rng, pools);
            if (source.length > options.maxInputLength ~/ 2) {
              source = source.substring(
                0,
                _clampSafeUtf16Offset(source, options.maxInputLength ~/ 4),
              );
            }

            MarkdownDocument docWithoutEdit = engine.parse(source);
            if ((seed & 1) == 0) {
              docWithoutEdit.outline;
              docWithoutEdit.remoteImageAddresses;
            }

            for (int step = 0; step < 30; step++) {
              final _GeneratedEdit generated = _generateEdit(rng, source);
              if (generated.nextSource.length > options.maxInputLength) {
                continue;
              }
              source = generated.nextSource;
              final String label =
                  'preset=$presetName seed=$seed step=$step (${generated.description})';

              try {
                final MarkdownReparsePlan planWithoutEdit = parser.plan(
                  docWithoutEdit,
                  source,
                );
                if (planWithoutEdit != MarkdownReparsePlan.incremental &&
                    planWithoutEdit != MarkdownReparsePlan.full) {
                  failures.add('$label [withoutEdit] getter=plan unexpected');
                }

                final IncrementalParseResult incWithoutEdit = parser
                    .parseIncremental(source, previousDocument: docWithoutEdit);
                final MarkdownDocument nextDoc = incWithoutEdit.document;
                if (!hasMaterializedDocumentSource(nextDoc)) {
                  failures.add(
                    '$label [withoutEdit] getter=hasMaterializedDocumentSource false',
                  );
                }
                if (cachedNormalizedSource(nextDoc) == null) {
                  failures.add(
                    '$label [withoutEdit] getter=cachedNormalizedSource null',
                  );
                }

                final MarkdownDocument fullDoc = engine.parse(source);
                _collectDifferentialFailures(
                  nextDoc,
                  fullDoc,
                  contextLabel: '$label [withoutEdit]',
                  failuresOut: failures,
                  previousDoc: docWithoutEdit,
                );

                docWithoutEdit = nextDoc;
              } catch (error) {
                failures.add(
                  '$label getter=exception error=${_singleLine(error)}',
                );
                break;
              }
            }
          }
        }

        if (failures.isNotEmpty) {
          final Set<String> failingSeedKeys = <String>{
            for (final String line in failures) _extractPresetAndSeedKey(line),
          };
          for (final String line in failures) {
            // ignore: avoid_print
            print(line);
          }
          fail(
            '30-step unhinted chain found ${failures.length} failure(s) '
            'across ${failingSeedKeys.length} seed(s).',
          );
        }
      },
    );

    test(
      'incremental parse matches full parse on seeded edits that reach and leave tight maxOutputBytes, maxTokens, and maxBlocks budgets',
      () {
        // Mutations: omit hasDocumentHitBudget(prevDoc) before the
        // incremental path, omit nextExpandedBytes >
        // budgets.maxOutputBytes, omit nextTokenCount >=
        // budgets.maxTokens, omit nextBlockCount >= budgets.maxBlocks,
        // or carry outside-window identities when the previous document hit
        // a budget (FallbackIdCarryOver.oldWithinBudgets) — each turns this
        // generator red.
        final List<String> failures = <String>[];
        final Map<String, int> incrementalSteps = <String, int>{};

        for (int p = 0; p < _budgetPresets.length; p++) {
          final (String presetName, MarkdownOptions options) =
              _budgetPresets[p];
          final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
          final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
            engine: engine,
          );

          for (final int seed in _defaultSeeds) {
            final _ParkMillerRng rng = _ParkMillerRng(seed * 7919 + p);
            String source =
                _budgetBaseDocuments[(seed + p) % _budgetBaseDocuments.length];
            MarkdownDocument docWithEdit = engine.parse(source);
            MarkdownDocument docWithoutEdit = docWithEdit;

            for (int step = 0; step < 10; step++) {
              final _GeneratedEdit generated = _generateBudgetEdit(rng, source);
              source = generated.nextSource;
              final String label =
                  'preset=$presetName seed=$seed step=$step (${generated.description})';

              try {
                final IncrementalParseResult incWithEdit = parser
                    .parseIncremental(
                      source,
                      previousDocument: docWithEdit,
                      edit: generated.edit,
                    );
                final IncrementalParseResult incWithoutEdit = parser
                    .parseIncremental(source, previousDocument: docWithoutEdit);
                final MarkdownDocument fullDoc = engine.parse(source);
                if (!fellBackToFullParse(incWithEdit)) {
                  incrementalSteps[presetName] =
                      (incrementalSteps[presetName] ?? 0) + 1;
                }

                _collectDifferentialFailures(
                  incWithEdit.document,
                  fullDoc,
                  contextLabel: '$label [withEdit]',
                  failuresOut: failures,
                  previousDoc: docWithEdit,
                );
                _collectDifferentialFailures(
                  incWithoutEdit.document,
                  fullDoc,
                  contextLabel: '$label [withoutEdit]',
                  failuresOut: failures,
                  previousDoc: docWithoutEdit,
                );

                docWithEdit = incWithEdit.document;
                docWithoutEdit = incWithoutEdit.document;
              } catch (error) {
                failures.add(
                  '$label getter=exception error=${_singleLine(error)}',
                );
                break;
              }
            }
          }
        }

        if (failures.isNotEmpty) {
          final Set<String> failingSeedKeys = <String>{
            for (final String line in failures) _extractPresetAndSeedKey(line),
          };
          for (final String line in failures) {
            // ignore: avoid_print
            print(line);
          }
          fail(
            'Tight-budget differential generator found ${failures.length} '
            'failure(s) across ${failingSeedKeys.length} seed(s).',
          );
        }
        for (final (String presetName, _) in _budgetPresets) {
          expect(
            incrementalSteps[presetName] ?? 0,
            greaterThan(0),
            reason: '$presetName never took the incremental path',
          );
        }
      },
    );
  });
}
