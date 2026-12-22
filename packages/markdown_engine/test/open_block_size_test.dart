// The block parser's open paragraph, the block it opens for most lines, and
// the inline resolver, which every parse, incremental parse and streamed
// update makes once, stay small enough for the VM to allocate inline, and
// the inline scanner's item, the object it makes for every text run,
// delimiter and node it reads, holds only what every item reads; the block
// engine makes its record of the blocks open at a line's start only for a
// line within reach of the block budget.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:test/test.dart';

import 'support/repo_root.dart';

/// The bytes the 64-bit VM allocates inline at most for one instance: an
/// object whose size fits the header's size tag (15 units of 16 bytes).
/// A larger one takes the runtime's slow allocation path on every open.
const int _inlineAllocationLimit = 240;

final RegExp _field = RegExp(
  r'^(?:late )?(?:final )?[\w<>?,. ]+? (\w+)(?: =|;)',
);

/// The instance fields [source] declares for the class [name], its
/// superclasses' and mixins' included: each member line of a class body,
/// as `dart format` writes it, that declares a field.
List<String> _declaredFields(String source, String name) {
  final Match header = RegExp(
    r'^(?:sealed |final |abstract |base )*(?:class|mixin) '
    '$name\\b([^{]*)\\{',
    multiLine: true,
  ).firstMatch(source)!;
  final List<String> fields = <String>[];
  for (final String line in source.substring(header.end).split('\n')) {
    if (line == '}') {
      break;
    }
    if (!line.startsWith('  ') || line.startsWith('   ')) {
      continue;
    }
    final String member = line.substring(2);
    if (member.startsWith('static ') ||
        member.contains(' get ') ||
        member.contains(' set ')) {
      continue;
    }
    final Match? m = _field.firstMatch(member);
    if (m != null && !member.substring(0, m.end).contains('(')) {
      fields.add(m.group(1)!);
    }
  }
  final String rest = header.group(1)!;
  final Match? superclass = RegExp(r'extends (\w+)').firstMatch(rest);
  final Match? mixins = RegExp(r'with ([\w, ]+)').firstMatch(rest);
  for (final String parent in <String>[
    if (superclass != null) superclass.group(1)!,
    if (mixins != null)
      ...mixins.group(1)!.split(',').map((String s) => s.trim()),
  ]) {
    fields.addAll(_declaredFields(source, parent));
  }
  return fields;
}

/// The instance size of a class with [fields] one-word fields: a one-word
/// header, rounded up to the 16-byte object alignment.
int _instanceSize(int fields) => (_declaredBytes(fields) + 15) & ~15;

/// The bytes a class with [fields] one-word fields declares: a one-word
/// header and the fields, before the 16-byte object alignment.
int _declaredBytes(int fields) => 8 + 8 * fields;

void main() {
  final String source = File(
    repoPath('packages/markdown_engine/lib/src/block_parser.dart'),
  ).readAsStringSync();
  final String inlineSource = File(
    repoPath('packages/markdown_engine/lib/src/inline_parser.dart'),
  ).readAsStringSync();

  // Mutations: keep the table's fields on the paragraph (red: 24 fields,
  // 208 bytes); keep a block budget refusal's bookkeeping on every open
  // block, the ends a refused line restores or the counts at a top-level
  // close (red: 22 or 24 fields); add any field to the open paragraph or
  // to every open block (red: the count moves, and with it the size this
  // test states).
  test('an open paragraph declares 20 fields, 176 bytes, under the inline '
      'allocation limit', () {
    final List<String> fields = _declaredFields(source, '_ParagraphOpenBlock');
    expect(fields, hasLength(20), reason: fields.join(', '));
    expect(fields, containsAll(<String>['table', 'blockId', 'mayHoistLists']));
    expect(_instanceSize(fields.length), 176);
    expect(
      _instanceSize(fields.length),
      lessThanOrEqualTo(_inlineAllocationLimit - 32),
      reason:
          '32 bytes of headroom below the inline allocation limit; a field '
          'a paragraph rarely needs belongs on a lazily allocated side '
          'object, as the table does',
    );
  });

  // A parse resolves a document's inlines through one resolver, so a
  // resolver past the inline allocation limit costs every parse and every
  // edit a call into the runtime. What only some documents need lives on
  // objects it holds: the footnote state (the citation order, the walk
  // positions and the footnote step's body cache) on one made when a
  // document cites or defines a footnote or a stream shares its citation
  // order; the map builder of a table cell holding an unescaped pipe and the
  // details blocks a citation's position is mapped through on its span
  // context; and the abbreviation keys a reused footnote body is checked
  // against on the stream's body cache. An incremental parse's id carry-over
  // is an argument of the one call that reads it, and the inlines a
  // heading's GitHub slug reads before the emoji and smart punctuation passes
  // are kept on its span context. Under `resolveHtml` the resolver holds the
  // "holds raw HTML" bits of the top-level blocks it resolved, which the
  // document stream's fold reads, and at 29 fields it fills the limit.
  // Mutations: put the footnote state back on the resolver (red: 35 fields,
  // 288 bytes); put the details frames, the pipe map builder, the id
  // carry-over or the heading slug source back on it (red: 30 or 31 fields,
  // 256 bytes); add any field to it (red: the count moves, and with it the
  // size this test states).
  test('an inline resolver declares 29 fields, 240 bytes, within the inline '
      'allocation limit', () {
    final List<String> fields = _declaredFields(
      inlineSource,
      '_InlineResolver',
    );
    expect(fields, hasLength(29), reason: fields.join(', '));
    expect(
      fields,
      containsAll(<String>['_sc', '_footnotes', '_tablePipeAt', '_topRawHtml']),
    );
    expect(fields, isNot(contains('idCarryOver')));
    expect(_declaredBytes(fields.length), 240);
    expect(_instanceSize(fields.length), 240);
    expect(
      _instanceSize(fields.length),
      lessThanOrEqualTo(_inlineAllocationLimit),
      reason:
          'a field only some documents need belongs on an object the '
          'resolver holds, as the footnote citations do',
    );
  });

  // The block engine, made for every parse and every edit, keeps the open
  // blocks at the start of a line only for a line recorded for a block
  // budget refusal, so it makes those lists at the first such line, not as
  // it is made. Mutation: make them with the engine (red: the fields take
  // an initializer).
  test('the block engine makes its line start record at the first line '
      'recorded for a refusal', () {
    final RegExp declaration = RegExp(
      r'^  (?:final )?[\w<>?, ]+ _lineStart(?:Stack|Ends)(?: = .*)?;$',
      multiLine: true,
    );
    final List<String> declarations = <String>[
      for (final Match m in declaration.allMatches(source)) m[0]!.trim(),
    ];
    expect(declarations, <String>[
      'List<_OpenBlock>? _lineStartStack;',
      'List<int>? _lineStartEnds;',
    ]);
  });

  // An inline item holds its node or delimiter run, its text range and the
  // links of the active and delimiter lists; a fact only some blocks need,
  // such as the escaped smart punctuation smart punctuation keeps, lives on
  // the scanner, made when a block needs it. Mutation: put that fact back
  // on every item (red: `smartLiteral` joins the list).
  test('an inline item declares only the fields every item reads', () {
    expect(_declaredFields(inlineSource, '_InlineItem'), <String>[
      '_node',
      'textStart',
      'textEnd',
      'isText',
      'delimChar',
      'delimCount',
      'origCount',
      'canOpen',
      'canClose',
      'isDelimiter',
      'isBracket',
      'bracketIsImage',
      'bracketActive',
      'delimStackLen',
      'savedDelimTail',
      'inlineDepth',
      'prevActive',
      'nextActive',
    ]);
  });

  // Every open block holds its id, span, kind and the flags closing it
  // reads; what a block budget refusal needs is recomputed when one
  // happens, from the line loop's record of a line within reach of the
  // budget and from the top-level blocks. Mutations: count getters or
  // methods as fields (red: `acceptsLines` or `extendSpan` joins the
  // list); skip a field with an initializer (red: `endsWithBlank` leaves
  // it); keep a refusal's bookkeeping on every open block (red: its fields
  // join the list).
  test('the field reader reads the fields every open block holds', () {
    expect(_declaredFields(source, '_OpenBlock'), <String>[
      'blockId',
      'startOffset',
      'endOffset',
      'startLine',
      'endLine',
      'isContainer',
      'endsWithBlank',
      'mayHoistLists',
    ]);
  });
}
