// The document the streamed-definitions suites stream: the shape of the
// release gate's medium document, with its link and footnote definitions
// after their uses.

/// A document holding [copies] times 19 module sections like the gate's medium
/// document: a heading, a paragraph citing a footnote and a reference link,
/// an image, a definition list, a table, a code block, a task list, a block
/// quote, then the link and footnote definitions after their uses.
///
/// Each copy defines the labels of the first unless [distinctLabels], when
/// every copy cites and defines labels of its own.
String mediumDefinitionsDocument({
  int copies = 1,
  bool distinctLabels = false,
}) {
  final StringBuffer out = StringBuffer()
    ..writeln('---')
    ..writeln('title: Platform SDK Reference Manual')
    ..writeln('---')
    ..writeln()
    ..writeln('# Platform SDK Reference Manual {#sdk-manual}')
    ..writeln()
    ..writeln(
      'A **CommonMark** pipeline for *high-throughput* rendering. See the '
      '[API docs](https://example.com/api) or ~~legacy hooks~~ AST.',
    )
    ..writeln()
    ..writeln('*[AST]: Abstract Syntax Tree')
    ..writeln();
  for (int copy = 0; copy < copies; copy++) {
    for (int section = 1; section <= 19; section++) {
      final String id = distinctLabels ? '$copy-$section' : '$section';
      out
        ..writeln('## $section. Subsystem Module $section {#module-$section}')
        ..writeln()
        ..writeln(
          'Module **$section** (<span class="badge">m$section</span>) '
          'validates payloads and produces AST trees[^mod-$id]. It '
          'resolves [module $section docs][mod-$id-ref] while keeping '
          '`inline_code_$section()` crisp.',
        )
        ..writeln()
        ..writeln('![Module $section](https://example.com/m-$section.svg)')
        ..writeln()
        ..writeln('Latency Invariant $section')
        ..writeln(': Sub-millisecond inline resolution across $section.')
        ..writeln()
        ..writeln('| Option | Default |')
        ..writeln('| :--- | ---: |')
        ..writeln('| `gfmTables` | `true` in $section |')
        ..writeln()
        ..writeln('```dart')
        ..writeln('void runModule$section() {}')
        ..writeln('```')
        ..writeln()
        ..writeln('- [x] Verified container closure ($section)')
        ..writeln('- [ ] Benchmark theme tokens ($section)')
        ..writeln()
        ..writeln('> Subsystem $section runs synchronously.')
        ..writeln()
        ..writeln(
          '[mod-$id-ref]: https://example.com/modules/$section "Module $section"',
        )
        ..writeln()
        ..writeln('[^mod-$id]: Footnote note for module $section.')
        ..writeln();
    }
  }
  return out.toString();
}
