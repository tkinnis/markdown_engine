import 'package:markdown_engine/markdown_engine.dart';

/// Budgets allowing the ~550 KB guide benchmark document to parse cleanly
/// above `MarkdownBudgets.defaultMaxInputLength` (`500000`).
const MarkdownBudgets guide550KbBudgets = MarkdownBudgets(
  maxInputLength: 2000000,
  maxBlocks: 100000,
  maxTokens: 2000000,
  maxOutputBytes: 8388608,
);

/// Synthetic K56 ~5,000-line document fixture paired with a top-of-document
/// single-character edit for suffix identity benchmarking.
final class K56EditFixture {
  /// Creates a [K56EditFixture].
  const K56EditFixture({
    required this.baseSource,
    required this.editedSource,
    required this.editStartOffset,
    required this.editOldEndOffset,
    required this.editNewEndOffset,
    required this.lineCount,
  });

  /// Initial ~5,000-line Markdown document.
  final String baseSource;

  /// Document after a 1-character insertion in section 1.
  final String editedSource;

  /// UTF-16 offset where the 1-character edit begins.
  final int editStartOffset;

  /// UTF-16 end offset in [baseSource].
  final int editOldEndOffset;

  /// UTF-16 end offset in [editedSource].
  final int editNewEndOffset;

  /// Total 1-based line count of [baseSource].
  final int lineCount;
}

/// Telemetry quantifying suffix block identity preservation after a top-of-doc
/// edit on the K56 5,000-line fixture.
final class SuffixIdentityTelemetry {
  /// Creates a [SuffixIdentityTelemetry] summary.
  const SuffixIdentityTelemetry({
    required this.totalBlocks,
    required this.suffixBlocks,
    required this.preservedBlockIds,
    required this.identicalInstances,
  });

  /// Total top-level blocks in the edited document.
  final int totalBlocks;

  /// Unchanged suffix blocks following the edited leading block.
  final int suffixBlocks;

  /// Suffix blocks whose `blockId` matched the previous document's block.
  final int preservedBlockIds;

  /// Suffix blocks whose Dart object identity (`identical(a, b)`) was reused.
  final int identicalInstances;

  /// Fraction of suffix blocks with preserved `blockId`s (`0.0` to `1.0`).
  double get preservedIdRatio =>
      suffixBlocks > 0 ? preservedBlockIds / suffixBlocks : 0.0;

  /// Fraction of suffix blocks with identical object instances (`0.0` to `1.0`).
  double get identicalInstanceRatio =>
      suffixBlocks > 0 ? identicalInstances / suffixBlocks : 0.0;

  /// Serializes this telemetry to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'totalBlocks': totalBlocks,
    'suffixBlocks': suffixBlocks,
    'preservedBlockIds': preservedBlockIds,
    'identicalInstances': identicalInstances,
    'preservedIdRatio': _round4(preservedIdRatio),
    'identicalInstanceRatio': _round4(identicalInstanceRatio),
  };
}

/// ~5,000-line (or medium) document paired with an isolated paragraph edit at a
/// chosen section.
final class LargeSectionEditFixture {
  /// Creates a [LargeSectionEditFixture].
  const LargeSectionEditFixture({
    required this.baseSource,
    required this.editedSource,
    required this.editStartOffset,
    required this.editOldEndOffset,
    required this.editNewEndOffset,
    required this.lineCount,
  });

  /// Unedited Markdown source.
  final String baseSource;

  /// Edited Markdown source with one paragraph updated in the target section.
  final String editedSource;

  /// UTF-16 start offset of the edit.
  final int editStartOffset;

  /// UTF-16 end offset of the edit in [baseSource].
  final int editOldEndOffset;

  /// UTF-16 end offset of the edit in [editedSource].
  final int editNewEndOffset;

  /// Total 1-based line count of [baseSource].
  final int lineCount;
}

/// Single one-character edit step in a multi-keystroke rebuild sequence.
final class KeystrokeEditStep {
  /// Creates a [KeystrokeEditStep].
  const KeystrokeEditStep({
    required this.source,
    required this.editStartOffset,
    required this.editOldEndOffset,
    required this.editNewEndOffset,
  });

  /// Complete document source after this one-character insertion.
  final String source;

  /// UTF-16 offset where the character was inserted.
  final int editStartOffset;

  /// UTF-16 end offset in the preceding step's source.
  final int editOldEndOffset;

  /// UTF-16 end offset in [source].
  final int editNewEndOffset;
}

/// Multi-keystroke fixture holding an initial ~5,000-line document and `N`
/// consecutive one-character edits in section 1.
final class KeystrokeSequenceFixture {
  /// Creates a [KeystrokeSequenceFixture].
  const KeystrokeSequenceFixture({
    required this.initialSource,
    required this.steps,
  });

  /// Initial ~5,000-line Markdown document before typing begins.
  final String initialSource;

  /// Consecutive one-character edit steps.
  final List<KeystrokeEditStep> steps;
}

/// Chunked streaming Markdown payload.
final class StreamingChunksFixture {
  /// Creates a [StreamingChunksFixture].
  const StreamingChunksFixture({
    required this.fullSource,
    required this.chunks,
  });

  /// Full concatenated Markdown document.
  final String fullSource;

  /// Ordered chunks whose concatenation equals [fullSource].
  final List<String> chunks;
}

/// Builds a ~1.5 KB technical Markdown snippet with YAML frontmatter, explicit
/// heading IDs, GFM tables, task lists, footnotes, reference links, remote
/// images, extended inline formatting, and sanitizable inline HTML.
String buildSmallBenchmarkDocument() {
  return '''---
title: Cache Eviction Policy
version: 0.2.1
tags: [cache, lru, gfm]
---

# Cache Eviction Policy {#cache-policy}

The ==bounded== **LRU cache** stores parsed `MarkdownDocument` instances keyed by source text and `MarkdownOptions` (<span class="badge" data-tier="core" onclick="noop()">v1</span>). Entries with ~~expired TTL~~ stale signatures are evicted in *O(1)* time (2^10^ slots, H~2~O cooling)[^lru]; see the [architecture overview][arch-doc] for details.

![Cache Topology](https://example.com/assets/cache-topology.png)

```dart
final MarkdownEngine engine = const MarkdownEngine(
  defaultOptions: MarkdownOptions.gfm(),
);
final MarkdownDocument doc = engine.parse(source);
final String html = doc.toHtml();
```

- [x] Deterministic UTF-16 `SourceSpan` tracking across all AST nodes
- [x] URL allowlist filtering for `javascript:` and `vbscript:` links
- [x] Bounded table column, row, and container nesting budgets
- [ ] Optional telemetry hook for custom slab allocators

> Keeping parsing and rendering strictly pure-Dart avoids WebView cold-start latency and guarantees identical HTML output across CLI, server, mobile, and desktop builds.

[arch-doc]: https://example.com/docs/cache "Cache Architecture"

[^lru]: Constant-time eviction backed by an intrusive doubly linked list.
''';
}

/// Builds a ~25 KB multi-section README document with YAML frontmatter,
/// footnotes, link reference definitions, abbreviations, definition lists,
/// remote images, sanitizable HTML spans, GFM tables, lists, and code fences.
String buildMediumBenchmarkDocument() {
  final StringBuffer out = StringBuffer()
    ..writeln('---')
    ..writeln('title: Platform SDK Reference Manual')
    ..writeln('status: stable')
    ..writeln('---')
    ..writeln()
    ..writeln('# Platform SDK Reference Manual {#sdk-manual}')
    ..writeln()
    ..writeln(
      'A deterministic, pure-Dart **CommonMark 0.31.2** and **GitHub Flavored Markdown** '
      'pipeline designed for *high-throughput* document rendering, live editors, and '
      'streaming feeds without WebView overhead. Explore the '
      '[API docs](https://example.com/api), inspect https://example.com/status, '
      'or review ~~legacy DOM hooks~~ ==sliver== AST rendering.',
    )
    ..writeln()
    ..writeln('*[AST]: Abstract Syntax Tree')
    ..writeln();

  for (int section = 1; section <= 19; section++) {
    out
      ..writeln('## $section. Subsystem Module $section {#module-$section}')
      ..writeln()
      ..writeln(
        'Module **$section** (<span class="badge" data-mod="$section" onclick="noop()">m$section</span>) '
        'validates incoming payloads against `MarkdownBudgets` and produces immutable '
        '`MarkdownBlockNode` trees[^mod-$section]. Every heading, list item, and table cell '
        'preserves its *1-based line span* and resolves [module $section docs][mod-$section-ref] '
        'while keeping `inline_code_$section()` crisp.',
      )
      ..writeln()
      ..writeln(
        '![Module $section Diagram](https://example.com/assets/module-$section.svg)',
      )
      ..writeln()
      ..writeln('Latency Invariant $section')
      ..writeln(': Sub-millisecond inline resolution across module $section.')
      ..writeln()
      ..writeln('| Option | Default | Type | Behavior |')
      ..writeln('| :--- | :---: | :--- | ---: |')
      ..writeln(
        '| `gfmTables` | `true` | `bool` | Parses aligned pipe tables in section $section |',
      )
      ..writeln(
        '| `gfmStrikethrough` | `true` | `bool` | Resolves ~~deleted spans~~ into `<del>` |',
      )
      ..writeln(
        '| `sanitizeUrls` | `true` | `bool` | Enforces `MarkdownUrlPolicy` on links & images |',
      )
      ..writeln(
        '| `maxNestingDepth` | `64` | `int` | Caps nested blockquotes and emphasis runs |',
      )
      ..writeln()
      ..writeln('```dart')
      ..writeln('void runModule$section(MarkdownEngine engine, String input) {')
      ..writeln(
        '  final MarkdownDocument doc = engine.parse(input, options: const MarkdownOptions.gfm());',
      )
      ..writeln('  final String html = doc.toHtml();')
      ..writeln('  assert(html.isNotEmpty);')
      ..writeln('}')
      ..writeln('```')
      ..writeln()
      ..writeln(
        '- [x] Verified CommonMark phase-1 container closure ($section)',
      )
      ..writeln(
        '- [x] Verified phase-2 delimiter stack resolution with **nested *emphasis***',
      )
      ..writeln(
        '- [ ] Benchmark custom theme tokens for dark/light contrast ($section)',
      )
      ..writeln()
      ..writeln(
        '> Subsystem $section runs synchronously in memory with zero filesystem I/O and '
        'deterministic output across Dart VM and native AOT binaries.',
      )
      ..writeln()
      ..writeln(
        '[mod-$section-ref]: https://example.com/modules/$section "Module $section Docs"',
      )
      ..writeln()
      ..writeln(
        '[^mod-$section]: Footnote verification note for subsystem module $section.',
      )
      ..writeln();
  }

  return out.toString();
}

/// Builds a ~25 KB document with YAML frontmatter, footnotes, link reference
/// definitions, and remote images paired with a mid-document paragraph edit
/// exercising full-reparse / block-reconciliation incremental updates.
LargeSectionEditFixture buildMediumIncrementalFootnoteFixture() {
  final String baseSource = buildMediumBenchmarkDocument();
  const String needle = 'validates incoming payloads against `MarkdownBudgets`';
  final int firstHit = baseSource.indexOf(needle);
  final int midHit = baseSource.indexOf(needle, firstHit + needle.length);
  final int editStart = midHit >= 0 ? midHit : firstHit;
  const String replacement =
      'validates incoming payloads, footnote back-references, and budgets';
  final String editedSource =
      '${baseSource.substring(0, editStart)}'
      '$replacement'
      '${baseSource.substring(editStart + needle.length)}';
  return LargeSectionEditFixture(
    baseSource: baseSource,
    editedSource: editedSource,
    editStartOffset: editStart,
    editOldEndOffset: editStart + needle.length,
    editNewEndOffset: editStart + replacement.length,
    lineCount: countDocumentLines(baseSource),
  );
}

/// Builds a ~5 KB rich Markdown document exercising built-in inline and display
/// OpenType TeX math (`tex_math_flutter`), multiple `pele_dart` Mermaid
/// diagrams (`flowchart` and `sequenceDiagram`) within the top viewport, GitHub
/// alerts, GFM tables, and remote image metadata.
String buildMathAndMermaidBenchmarkDocument() {
  return r'''# Symbolic Math & Diagram Pipeline {#math-mermaid}

Inline formulas $E = mc^2$, $e^{i\pi} + 1 = 0$, and \(\frac{a + b}{2}\) align to the alphabetic text baseline alongside $\sum_{k=1}^{n} k^2 = \frac{n(n+1)(2n+1)}{6}$.

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

```mermaid
flowchart LR
  Source["Markdown Source"] --> Parser["Pure-Dart AST"]
  Parser --> Math["OpenType TexMath"]
  Parser --> Diagram["VectorGraphic Mermaid"]
  Math --> Viewport["SliverViewport"]
  Diagram --> Viewport
```

```mermaid
sequenceDiagram
  participant Editor
  participant View
  participant Cache
  Editor->>View: update source
  View->>Cache: lookup math and diagram
  Cache-->>View: DisplayList + VectorGraphic
```

$$
\mathbf{H}(s) = \frac{\omega_n^2}{s^2 + 2\zeta\omega_n s + \omega_n^2}
$$

> [!TIP]
> Cached `DisplayList` and `VectorGraphic` entries avoid redundant layout across scroll and theme updates.

![Pipeline Architecture](https://example.com/assets/math-mermaid-pipeline.svg)

| Stage | Complexity | Representation |
| :--- | :---: | ---: |
| Math layout | $O(N)$ | `DisplayList` |
| Diagram compile | $O(\|V\| + \|E\|)$ | `VectorGraphic` |
''';
}

/// Builds a 30-chunk mixed-content streaming fixture with a settled rich prefix
/// (heading, display TeX math, Mermaid diagram, and GitHub alert) followed by
/// streaming trailing prose and list chunks.
StreamingChunksFixture buildMixedStreaming30ChunksFixture() {
  const List<String> chunks = <String>[
    '# Hybrid Mixed-Content ',
    'Stream\n\n\$\$\n\\int_{0}^{\\infty} e^{-x^2}\\,dx = ',
    '\\frac{\\sqrt{\\pi}}{2}\n\$\$\n\n',
    '```mermaid\nflowchart LR\n  S["Settled Sliver"] --> ',
    'T["Tail Canvas"]\n```\n\n',
    '> [!TIP]\n> Settled math, Mermaid, and alert blocks stay frozen ',
    'while trailing prose streams incrementally.\n\n',
    '![Stream Diagram](https://example.com/assets/stream-architecture.png)\n\n',
    'Trailing ',
    'prose ',
    'tokens ',
    'stream ',
    'into ',
    'the ',
    'dedicated ',
    'tail ',
    'canvas ',
    'without ',
    'rebuilding ',
    'settled ',
    'widgets.\n\n',
    '- Preserves ',
    'frozen **TexMath** ',
    'and **VectorGraphic** ',
    'render objects\n',
    '- Keeps ',
    'selection ',
    'continuous ',
    'across ',
    'slivers.\n',
  ];
  return StreamingChunksFixture(fullSource: chunks.join(), chunks: chunks);
}

/// Builds an HTML-heavy ~28 KB README exercising `<div align>`, `<picture>`
/// with multi-candidate `<source srcset>`, badge `<a href><img></a>`, HTML
/// `<table>`, `<details>`, `<kbd>`, `<abbr>`, and `<figure>` blocks mixed with
/// GFM prose and sanitizable attributes.
String buildHtmlHeavyReadmeDocument() {
  final StringBuffer out = StringBuffer()
    ..writeln('<div align="center">')
    ..writeln()
    ..writeln('<picture>')
    ..writeln(
      '  <source media="(prefers-color-scheme: dark)" srcset="https://example.com/banner-dark.png 1x, https://example.com/banner-dark-2x.png 2x">',
    )
    ..writeln(
      '  <source media="(prefers-color-scheme: light)" srcset="https://example.com/banner-light.png 1x, https://example.com/banner-light-2x.png 2x">',
    )
    ..writeln(
      '  <img alt="Project Banner" src="https://example.com/banner-light.png" width="80%" height="180" data-banner="hero">',
    )
    ..writeln('</picture>')
    ..writeln()
    ..writeln('# Cross-Platform Rendering Engine')
    ..writeln()
    ..writeln(
      '<a href="https://example.com/ci"><img src="https://example.com/badge-ci.svg" alt="CI"></a> '
      '<a href="https://example.com/pub"><img src="https://example.com/badge-pub.svg" alt="Pub"></a> '
      '<a href="https://example.com/cov"><img src="https://example.com/badge-cov.svg" alt="Coverage"></a>',
    )
    ..writeln()
    ..writeln('</div>')
    ..writeln();

  for (int i = 1; i <= 18; i++) {
    out
      ..writeln('## $i. Subsystem Overview & HTML Interop')
      ..writeln()
      ..writeln(
        'Press <kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>P</kbd> or follow '
        '<a href="https://example.com/docs/$i" onclick="noop()">Section $i Reference</a> to '
        'inspect <abbr title="Abstract Syntax Tree">AST</abbr> diagnostics '
        'and H<sub>2</sub>O / x<sup>$i</sup> formatting.',
      )
      ..writeln()
      ..writeln('<table data-section="$i">')
      ..writeln('  <thead>')
      ..writeln(
        '    <tr><th align="left">Component</th><th align="center">Mode</th><th align="right">Budget</th></tr>',
      )
      ..writeln('  </thead>')
      ..writeln('  <tbody>')
      ..writeln(
        '    <tr><td>Stage $i Parser</td><td align="center"><code>strict</code></td><td align="right">${i * 256} KB</td></tr>',
      )
      ..writeln(
        '    <tr><td>HTML Sanitizer</td><td align="center"><code>github</code></td><td align="right">${i * 64} nodes</td></tr>',
      )
      ..writeln('  </tbody>')
      ..writeln('</table>')
      ..writeln()
      ..writeln('<details${i.isEven ? ' open' : ''}>')
      ..writeln('<summary>Configuration Matrix $i</summary>')
      ..writeln()
      ..writeln('- Verify `MarkdownUrlPolicy` allowlist for module $i')
      ..writeln(
        '- Preserve `<picture>` dark and light `<source>` media queries',
      )
      ..writeln()
      ..writeln('</details>')
      ..writeln()
      ..writeln('<figure>')
      ..writeln(
        '  <img src="https://example.com/arch-$i.png" alt="Diagram $i" width="640" height="320">',
      )
      ..writeln(
        '  <figcaption>Figure $i: Deterministic block and inline pipeline.</figcaption>',
      )
      ..writeln('</figure>')
      ..writeln();
  }

  return out.toString();
}

/// Builds the K56 ~5,000-line multi-feature Markdown document and a paired
/// top-of-document 1-character edit for suffix identity measurement.
K56EditFixture buildK56DocumentFixture() {
  const int sections = 264;
  final StringBuffer base = StringBuffer()
    ..writeln('# K56 Large Technical Specification')
    ..writeln();
  final StringBuffer edited = StringBuffer()..write(base.toString());

  int editStartOffset = 0;
  int editOldEndOffset = 0;
  int editNewEndOffset = 0;

  for (int i = 1; i <= sections; i++) {
    final String heading = '## $i. Architecture & Protocol Layer $i\n\n';
    base.write(heading);
    edited.write(heading);

    if (i == 1) {
      const String pBase =
          'Lead paragraph 1 anchors interactive editing latency and suffix '
          'identity stability across five thousand lines of Markdown';
      editStartOffset = base.length + pBase.length;
      base.write('$pBase.\n\n');
      edited.write('${pBase}s.\n\n');
      editOldEndOffset = editStartOffset;
      editNewEndOffset = editStartOffset + 1;
    } else {
      final String imageSnippet = i % 8 == 0
          ? ' ![Layer $i Diagram](https://example.com/spec/layer-$i.png)'
          : '';
      final String htmlSnippet = i % 12 == 0
          ? ' <span data-layer="$i" onclick="noop()">stage-$i</span>'
          : '';
      final String para =
          'Section **$i** combines *inline emphasis*, `code_span_$i`, '
          '[specification links](https://example.com/spec/$i), and inline math '
          r'$f(x) = x^2 + 1$ without quadratic backtracking.'
          '$imageSnippet$htmlSnippet\n\n';
      base.write(para);
      edited.write(para);
    }

    final String body =
        '> [!NOTE]\n'
        '> Callout $i validates container closure and alert rendering.\n\n'
        '| Column A | Column B | Column C |\n'
        '| :--- | :---: | ---: |\n'
        '| `row_${i}_1` | ${i * 10} | `ok` |\n'
        '| `row_${i}_2` | ${i * 20} | `verified` |\n\n'
        '- [x] Primary check $i\n'
        '- [ ] Secondary check $i with nested `inline` token\n\n'
        '```dart\n'
        'int computeStage$i(int input) => (input * $i) ^ 0x5F3759DF;\n'
        '```\n\n';
    base.write(body);
    edited.write(body);
  }

  final String baseStr = base.toString();
  return K56EditFixture(
    baseSource: baseStr,
    editedSource: edited.toString(),
    editStartOffset: editStartOffset,
    editOldEndOffset: editOldEndOffset,
    editNewEndOffset: editNewEndOffset,
    lineCount: countDocumentLines(baseStr),
  );
}

/// Builds a ~550 KB (`>= 563,200` bytes) user-guide Markdown document with
/// frontmatter, footnotes, reference links, remote images, and sanitizable HTML.
String buildGuide550KbDocument() {
  final StringBuffer out = StringBuffer()
    ..writeln('---')
    ..writeln('title: Comprehensive Engineering & User Reference Guide')
    ..writeln('edition: enterprise')
    ..writeln('---')
    ..writeln()
    ..writeln('# Comprehensive Engineering & User Reference Guide {#guide-top}')
    ..writeln()
    ..writeln(
      'This 550 KB handbook exercises full-document parsing throughput and '
      'memory locality across long chapters, tables, code blocks, footnotes, '
      'reference links, remote images, and lists.',
    )
    ..writeln();

  int chapter = 0;
  while (out.length < 565000) {
    chapter++;
    out
      ..writeln('## Chapter $chapter: Subsystem Operations & Diagnostics')
      ..writeln()
      ..writeln(
        'Chapter **$chapter** (<span data-chapter="$chapter" onclick="noop()">c$chapter</span>) '
        'documents the deterministic block phase, delimiter-stack inline resolution, '
        'URL policy enforcement, and sliver virtualization invariants for '
        '[module $chapter][guide-ref-$chapter][^guide-fn-$chapter]. '
        'Every paragraph keeps UTF-16 `SourceSpan` coordinates aligned with '
        'raw buffer offsets while avoiding intermediate DOM allocations.',
      )
      ..writeln()
      ..writeln(
        '![Chapter $chapter Overview](https://example.com/guide/chapter-$chapter.png)',
      )
      ..writeln()
      ..writeln('### $chapter.1 Configuration Parameters')
      ..writeln()
      ..writeln('| Parameter | Default | Scope | Description |')
      ..writeln('| :--- | :---: | :--- | :--- |')
      ..writeln(
        '| `gfmTables` | `true` | Block | Enables pipe table alignment and cell escaping in chapter $chapter |',
      )
      ..writeln(
        '| `gfmAutolinks` | `true` | Inline | Expands bare `https://` and `www.` links with trailing-punctuation trim |',
      )
      ..writeln(
        '| `sanitizeUrls` | `true` | Export | Applies `MarkdownUrlPolicy` before emitting `href` or `src` attributes |',
      )
      ..writeln()
      ..writeln('```dart')
      ..writeln('final class GuideChapter$chapter {')
      ..writeln('  const GuideChapter$chapter(this.engine);')
      ..writeln('  final MarkdownEngine engine;')
      ..writeln(
        '  MarkdownDocument load(String text) => engine.parse(text, options: const MarkdownOptions(budgets: guide550KbBudgets));',
      )
      ..writeln('}')
      ..writeln('```')
      ..writeln()
      ..writeln('1. Parse container blocks in a single forward line scan.')
      ..writeln(
        '2. Resolve link definitions and inline emphasis runs linearly.',
      )
      ..writeln(
        '3. Reuse unchanged AST subtrees across incremental edits in chapter $chapter.',
      )
      ..writeln()
      ..writeln(
        '[guide-ref-$chapter]: https://example.com/guide/$chapter "Chapter $chapter"',
      )
      ..writeln()
      ..writeln(
        '[^guide-fn-$chapter]: Chapter $chapter architectural verification note.',
      )
      ..writeln();
  }

  return out.toString();
}

/// Builds a ~5,000-line (`208`-section) GFM document with remote images and an
/// isolated paragraph edit in [targetSection] (`1` = top, `104` = middle,
/// `208` = end).
LargeSectionEditFixture buildLargeSectionEditFixture({
  required int targetSection,
}) {
  const int totalSections = 208;
  assert(
    targetSection >= 1 && targetSection <= totalSections,
    'targetSection must be in 1..$totalSections',
  );

  final StringBuffer base = StringBuffer()
    ..writeln('# Enterprise Architecture & Specification Corpus')
    ..writeln()
    ..writeln(
      'This synthetic **5,000-line** technical manual exercises full-document parsing '
      'and isolated incremental edits with blank-line block boundaries.',
    )
    ..writeln();

  final StringBuffer edited = StringBuffer()..write(base.toString());
  int editStartOffset = 0;
  int editOldEndOffset = 0;
  int editNewEndOffset = 0;

  for (int i = 1; i <= totalSections; i++) {
    final String heading = '## Section $i: Pipeline Stage & Storage\n\n';
    final String imagePart = i % 16 == 0
        ? ' ![Stage $i Diagram](https://example.com/s/stage-$i.svg)'
        : '';
    final String introParagraph =
        'Section **$i** explains how containers close across blank lines so '
        '`IncrementalMarkdownParser` reuses untouched prefix and suffix blocks. '
        'See [stage $i](https://example.com/s/$i) for span offsets.$imagePart\n\n';

    final String editableOriginal =
        'Invariant $i states every `ParagraphNode` keeps a stable `blockId` '
        'and *monotonic* UTF-16 `SourceSpan` offsets across edits.\n\n';
    final String editableModified =
        'Invariant $i confirms every `ParagraphNode` keeps a stable `blockId`, '
        '*monotonic* UTF-16 `SourceSpan` offsets, and exact HTML parity across edits.\n\n';

    final String table =
        '| Metric | Stage $i | Budget |\n'
        '| :--- | :---: | ---: |\n'
        '| `tokens` | `${i * 12}` | `500000` |\n'
        '| `blocks` | `${i * 5}` | `50000` |\n'
        '| `depth` | `${(i % 6) + 1}` | `64` |\n\n';

    final String list =
        '- Normalize line endings for stage $i\n'
        '- Apply `MarkdownUrlPolicy` on external links\n'
        '- Escape entities inside `<pre><code>` blocks\n'
        '- Preserve ~~strict~~ compatibility options\n\n';

    final String code =
        '```dart\n'
        'final int sum$i = ${i * 31} ^ 0x5A5A;\n'
        'final String id$i = \'stage-$i\';\n'
        '```\n\n';

    final String quote =
        '> Note $i: Pure-Dart execution keeps frame times predictable.\n\n';

    base.write(heading);
    edited.write(heading);

    base.write(introParagraph);
    edited.write(introParagraph);

    if (i == targetSection) {
      editStartOffset = base.length;
      base.write(editableOriginal);
      edited.write(editableModified);
      editOldEndOffset = base.length - 2;
      editNewEndOffset = edited.length - 2;
    } else {
      base.write(editableOriginal);
      edited.write(editableOriginal);
    }

    base
      ..write(table)
      ..write(list)
      ..write(code)
      ..write(quote);
    edited
      ..write(table)
      ..write(list)
      ..write(code)
      ..write(quote);
  }

  final String baseSource = base.toString();
  return LargeSectionEditFixture(
    baseSource: baseSource,
    editedSource: edited.toString(),
    editStartOffset: editStartOffset,
    editOldEndOffset: editOldEndOffset,
    editNewEndOffset: editNewEndOffset,
    lineCount: countDocumentLines(baseSource),
  );
}

/// Builds a 30-step one-character keystroke edit sequence in section 1 of the
/// ~5,000-line document.
KeystrokeSequenceFixture buildKeystroke30EditsFixture({int editCount = 30}) {
  final K56EditFixture k56 = buildK56DocumentFixture();
  final String initial = k56.baseSource;
  final int baseInsertOffset = k56.editStartOffset;
  final String prefix = initial.substring(0, baseInsertOffset);
  final String suffix = initial.substring(baseInsertOffset);

  const String typedChars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final List<KeystrokeEditStep> steps = <KeystrokeEditStep>[];
  final StringBuffer typed = StringBuffer();

  for (int i = 0; i < editCount; i++) {
    final int stepOffset = baseInsertOffset + i;
    typed.write(typedChars[i % typedChars.length]);
    steps.add(
      KeystrokeEditStep(
        source: '$prefix$typed$suffix',
        editStartOffset: stepOffset,
        editOldEndOffset: stepOffset,
        editNewEndOffset: stepOffset + 1,
      ),
    );
  }

  return KeystrokeSequenceFixture(initialSource: initial, steps: steps);
}

/// Builds a 50-chunk streaming Markdown document fixture.
StreamingChunksFixture buildStreaming50ChunksFixture({int chunkCount = 50}) {
  const String full = '''# Streaming Response Walkthrough

When rendering token-by-token responses from an **HTTP SSE stream**, re-parsing the entire transcript from scratch on every token scales quadratically as the answer grows.

![Streaming Pipeline](https://example.com/assets/streaming-pipeline.svg)

## 1. Settled Prefix Freezing

`StreamingMarkdownController` keeps a frozen list of completed top-level blocks (`settledBlocks`) separated by blank-line boundaries. Only the active trailing block slice is re-parsed on each incoming chunk.

- Completed headings and paragraphs avoid redundant inline resolution.
- Stable `blockId` values let Flutter `CustomScrollView` slivers preserve selection and scroll offsets.
- Calling `finish()` reconciles the buffer for exact parity with `MarkdownEngine.parse`.

## 2. Example Streaming Loop

```dart
final StreamingMarkdownController controller = StreamingMarkdownController(
  options: const MarkdownOptions.gfm(),
);

for (final String chunk in tokenStream) {
  final MarkdownDocument snapshot = controller.append(chunk);
  renderBlocks(snapshot.blocks);
}

final MarkdownDocument finalDoc = controller.finish();
```

## 3. Observed Properties

| Phase | Scope | Allocation Profile |
| :--- | :--- | :--- |
| Settled prefix | Frozen `MarkdownBlockNode` list | Zero re-parse per chunk |
| Active tail | Unsettled trailing blocks only | Bounded by tail block size |
| Finalization | Full parity reconciliation | Single pass at stream end |

> Because settled prefix blocks stay immutable across `append()` calls, tail latency remains bounded even as long technical explanations accumulate multiple code blocks, lists, and GFM tables.

## 4. Security During Streaming

Even partial chunks enforce `MarkdownUrlPolicy`, GFM `tagfilter`, and `MarkdownBudgets` so untrusted model outputs cannot inject `javascript:` links or exceed nesting caps mid-stream.

- [x] Reject unsafe URL schemes incrementally
- [x] Escape disallowed raw HTML tags (`<script>`, `<iframe>`, `<style>`)
- [x] Bound input length and container nesting depth

## 5. Summary

Pairing `StreamingMarkdownController` with sliver-based widgets yields smooth 60/120 fps scrolling across long streaming replies without embedding a browser engine.
''';

  final List<String> chunks = <String>[];
  final int totalLen = full.length;
  for (int i = 0; i < chunkCount; i++) {
    final int start = (i * totalLen) ~/ chunkCount;
    final int end = ((i + 1) * totalLen) ~/ chunkCount;
    if (end > start) {
      chunks.add(full.substring(start, end));
    }
  }

  return StreamingChunksFixture(fullSource: full, chunks: chunks);
}

/// Runs a single incremental edit on [fixture] and computes suffix block
/// identity telemetry between the base and edited documents.
({IncrementalParseResult result, SuffixIdentityTelemetry telemetry})
measureSuffixIdentityEdit(
  K56EditFixture fixture, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
    engine: engine,
  );
  final MarkdownDocument prevDoc = engine.parse(
    fixture.baseSource,
    options: options,
  );
  final IncrementalParseResult res = inc.parseIncremental(
    fixture.editedSource,
    previousDocument: prevDoc,
    editStartOffset: fixture.editStartOffset,
    editOldEndOffset: fixture.editOldEndOffset,
    editNewEndOffset: fixture.editNewEndOffset,
    options: options,
  );

  final List<MarkdownBlockNode> oldBlocks = prevDoc.blocks;
  final List<MarkdownBlockNode> newBlocks = res.document.blocks;
  final int count = oldBlocks.length < newBlocks.length
      ? oldBlocks.length
      : newBlocks.length;
  const int suffixStart = 3;
  int suffixTotal = 0;
  int preservedIds = 0;
  int identicalNodes = 0;
  for (int i = suffixStart; i < count; i++) {
    suffixTotal++;
    if (oldBlocks[i].blockId == newBlocks[i].blockId) {
      preservedIds++;
    }
    if (identical(oldBlocks[i], newBlocks[i])) {
      identicalNodes++;
    }
  }

  return (
    result: res,
    telemetry: SuffixIdentityTelemetry(
      totalBlocks: newBlocks.length,
      suffixBlocks: suffixTotal,
      preservedBlockIds: preservedIds,
      identicalInstances: identicalNodes,
    ),
  );
}

/// Counts 1-based newline-delimited lines in [text].
int countDocumentLines(String text) {
  if (text.isEmpty) {
    return 0;
  }
  int count = 0;
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      count++;
    }
  }
  return text.endsWith('\n') ? count : count + 1;
}

double _round4(double value) => (value * 10000.0).roundToDouble() / 10000.0;
