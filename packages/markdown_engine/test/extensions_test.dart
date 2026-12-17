import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import 'support/repo_root.dart';

void main() {
  const MarkdownEngine engine = MarkdownEngine(
    defaultOptions: MarkdownOptions.extended(),
  );
  final String root = corpusRoot;

  group('Corpus extensions', () {
    test(
      'parses GitHub blockquote alerts and preserves regular blockquotes',
      () {
        final String source = File(
          '$root/extensions/alerts.md',
        ).readAsStringSync();
        final MarkdownDocument doc = engine.parse(source);

        final List<AlertNode> alerts = doc.blocks
            .whereType<AlertNode>()
            .toList();
        expect(alerts.length, 5);
        expect(alerts.map((AlertNode a) => a.kind).toList(), <AlertKind>[
          AlertKind.note,
          AlertKind.tip,
          AlertKind.important,
          AlertKind.warning,
          AlertKind.caution,
        ]);
        expect(alerts[1].children.whereType<ListNode>().length, 1);

        final List<BlockQuoteNode> quotes = doc.blocks
            .whereType<BlockQuoteNode>()
            .toList();
        expect(quotes.length, 1);
        expect(doc.toHtml(), contains('markdown-alert-warning'));
      },
    );

    test(
      'extracts leading YAML and TOML frontmatter without hijacking body HR',
      () {
        final String yamlSrc = File(
          '$root/extensions/frontmatter.md',
        ).readAsStringSync();
        final MarkdownDocument yamlDoc = engine.parse(yamlSrc);

        expect(yamlDoc.frontmatter, isNotNull);
        expect(yamlDoc.frontmatter!.format, 'yaml');
        expect(
          yamlDoc.frontmatter!['title'],
          'Specification Compliance Report',
        );
        expect(yamlDoc.frontmatter!['tags'], <Object?>['commonmark', 'gfm']);
        expect(yamlDoc.frontmatter!['draft'], isFalse);
        expect(yamlDoc.blocks.whereType<FrontmatterNode>().length, 1);
        expect(yamlDoc.blocks.whereType<ThematicBreakNode>().length, 1);
        expect(yamlDoc.toHtml(), contains('<hr />'));
        expect(
          yamlDoc.toHtml(),
          isNot(contains('Specification Compliance Report')),
        );

        const String tomlSrc = '+++\ntitle = "TOML"\ncount = 3\n+++\n\nBody\n';
        final MarkdownDocument tomlDoc = engine.parse(tomlSrc);
        expect(tomlDoc.frontmatter?.format, 'toml');
        expect(tomlDoc.frontmatter?['title'], 'TOML');
        expect(tomlDoc.frontmatter?['count'], 3);
      },
    );

    test(
      'parses nested YAML mappings, sequences of mappings, and block scalars',
      () {
        // Mutation: ignore indentation or skip colon-less lines in
        // `_parseYamlEntries` -> fails `author` map equality and `summary`
        // block-scalar equality.
        final String nestedSrc = File(
          '$root/github/inputs/frontmatter-nested-yaml.md',
        ).readAsStringSync();
        final MarkdownDocument nestedDoc = engine.parse(nestedSrc);

        expect(nestedDoc.frontmatter, isNotNull);
        expect(nestedDoc.frontmatter!.format, 'yaml');
        expect(nestedDoc.frontmatter!.entries.keys.toList(), <String>[
          'title',
          'author',
          'summary',
        ]);
        expect(nestedDoc.frontmatter!['title'], 'Release Manual');
        expect(nestedDoc.frontmatter!['author'], <String, Object?>{
          'name': 'Ada Lovelace',
          'role': 'Maintainer',
        });
        expect(
          () =>
              (nestedDoc.frontmatter!['author']! as Map<String, Object?>)['x'] =
                  1,
          throwsUnsupportedError,
        );
        expect(
          nestedDoc.frontmatter!['summary'],
          'Multi-line scalar\nvalue in YAML.\n',
        );
        expect(nestedDoc.toHtml(), '<h1>Body After Nested Frontmatter</h1>\n');

        const String richYaml = '''
---
lit_strip: |-
  alpha
  beta
lit_keep: |+
  alpha

folded: >
  first
  second

  third
folded_strip: >-
  one
  two
authors:
  - name: Ada Lovelace
    role: Maintainer
  - name: Grace Hopper
    role: Reviewer
---

Body
''';
        final MarkdownDocument richDoc = engine.parse(richYaml);
        expect(richDoc.frontmatter, isNotNull);
        expect(richDoc.frontmatter!['lit_strip'], 'alpha\nbeta');
        expect(richDoc.frontmatter!['lit_keep'], 'alpha\n\n');
        expect(richDoc.frontmatter!['folded'], 'first second\nthird\n');
        expect(richDoc.frontmatter!['folded_strip'], 'one two');
        expect(richDoc.frontmatter!['authors'], <Object?>[
          <String, Object?>{'name': 'Ada Lovelace', 'role': 'Maintainer'},
          <String, Object?>{'name': 'Grace Hopper', 'role': 'Reviewer'},
        ]);
      },
    );

    test(
      'falls back to empty entries on unsupported YAML constructs and depth past maxStructuredDepth',
      () {
        // Mutation: cap depth at 17 instead of
        // `MarkdownFrontmatter.maxStructuredDepth` (16) -> fails the depth-17
        // raw-fallback assertion; returning partial maps on anchor/alias, tag,
        // complex key, flow, tab, or inconsistent dedent fails empty checks.
        expect(MarkdownFrontmatter.maxStructuredDepth, 16);

        String buildNestedMap(int levels) {
          final StringBuffer buf = StringBuffer('---\n');
          for (int level = 1; level < levels; level++) {
            buf
              ..write('  ' * (level - 1))
              ..writeln('k$level:');
          }
          buf
            ..write('  ' * (levels - 1))
            ..writeln('k$levels: leaf')
            ..writeln('---')
            ..writeln()
            ..writeln('Body');
          return buf.toString();
        }

        final MarkdownDocument depth16 = engine.parse(buildNestedMap(16));
        expect(depth16.frontmatter, isNotNull);
        Map<String, Object?> current = depth16.frontmatter!.entries;
        for (int level = 1; level < 16; level++) {
          final Object? child = current['k$level'];
          expect(child, isA<Map<String, Object?>>(), reason: 'level $level');
          current = child! as Map<String, Object?>;
        }
        expect(current['k16'], 'leaf');

        final MarkdownDocument depth17 = engine.parse(buildNestedMap(17));
        expect(depth17.frontmatter, isNotNull);
        expect(depth17.frontmatter!.entries, isEmpty);
        expect(depth17.frontmatter!.raw, contains('k17: leaf'));

        final List<({String name, String source})>
        unsupported = <({String name, String source})>[
          (
            name: 'anchors and aliases',
            source:
                '---\ndefaults: &def\n  role: Maintainer\nauthor:\n  <<: *def\n  name: Ada\n---\n\nBody\n',
          ),
          (
            name: 'explicit tags',
            source: '---\nversion: !custom 1\n---\n\nBody\n',
          ),
          (
            name: 'complex mapping keys',
            source: '---\n? complex_key\n: value\n---\n\nBody\n',
          ),
          (
            name: 'unclosed multi-line flow array',
            source: '---\ntags: [\n  a,\n  b\n]\n---\n\nBody\n',
          ),
          (name: 'flow mapping', source: '---\nmeta: {a: 1}\n---\n\nBody\n'),
          (
            name: 'tab indentation',
            source: '---\nauthor:\n\tname: Ada\n---\n\nBody\n',
          ),
          (
            name: 'inconsistent dedent',
            source: '---\na:\n    b: 1\n  c: 2\n---\n\nBody\n',
          ),
        ];
        for (final ({String name, String source}) item in unsupported) {
          final MarkdownDocument doc = engine.parse(item.source);
          expect(doc.frontmatter, isNotNull, reason: item.name);
          expect(doc.frontmatter!.entries, isEmpty, reason: item.name);
          expect(doc.frontmatter!.raw.trim(), isNotEmpty, reason: item.name);
        }
      },
    );

    test(
      'parses flat YAML through the unified parser with inline comments, quoted keys, unescaping, and malformed fallback',
      () {
        // Mutations that must fail this test:
        // (a) Route flat-looking YAML to a separate parser that skips inline
        //     comments, quote-aware colons, key unquoting, or malformed checks
        //     -> breaks `tags`, `a:b`, `quoted_key`, `empty`, and malformed
        //     inputs.
        // (b) Strip quotes without unescaping in `_tryUnescapeYamlQuoted` or
        //     omit `@`, backtick, or `%` rejection -> fails escape assertions
        //     or returns non-empty maps on reserved starters / directives.
        const String flatRich = '''
---
tags: # inline comment before block sequence
  - a # item comment
  - b
title: Hello # trailing comment
quoted_hash: "a # b"
url: https://example.com#frag
"a:b": val
"quoted_key": Hi
'k:1': "a \\"b\\" \\\\ \\n \\t \\r \\/ \\u0041"
'it''s': 'don''t'
empty:
after_empty: ok
---

Body
''';
        final MarkdownDocument doc = engine.parse(flatRich);
        expect(doc.frontmatter, isNotNull);
        final Map<String, Object?> entries = doc.frontmatter!.entries;
        expect(entries['tags'], <Object?>['a', 'b']);
        expect(entries['title'], 'Hello');
        expect(entries['quoted_hash'], 'a # b');
        expect(entries['url'], 'https://example.com#frag');
        expect(entries['a:b'], 'val');
        expect(entries['quoted_key'], 'Hi');
        expect(entries['k:1'], 'a "b" \\ \n \t \r / A');
        expect(entries["it's"], "don't");
        expect(entries.containsKey('empty'), isTrue);
        expect(entries['empty'], isNull);
        expect(entries['after_empty'], 'ok');

        final List<({String name, String source})>
        malformed = <({String name, String source})>[
          (
            name: 'colon-less line',
            source: '---\ntitle: Ok\njust text\n---\n\nBody\n',
          ),
          (name: 'bare URL', source: '---\nhttps://example.com\n---\n\nBody\n'),
          (
            name: 'colon without space',
            source: '---\ntitle:NoSpace\n---\n\nBody\n',
          ),
          (
            name: 'quoted colon key with anchor value',
            source: '---\n"a:b": &def x\n---\n\nBody\n',
          ),
          (
            name: 'unclosed double quote',
            source: '---\ntitle: "unclosed\n---\n\nBody\n',
          ),
          (
            name: 'unclosed single quote',
            source: "---\ntitle: 'unclosed\n---\n\nBody\n",
          ),
          (
            name: 'post-quote trailing token',
            source: '---\ntitle: "a" extra\n---\n\nBody\n',
          ),
          (
            name: 'indented orphan list item',
            source: '---\ntitle: Hi\n  - orphan\n---\n\nBody\n',
          ),
          (
            name: 'zero-indent orphan list item',
            source: '---\ntitle: Hi\n- orphan\n---\n\nBody\n',
          ),
          (
            name: 'misaligned sequence item',
            source: '---\ntags:\n  - a\n- b\n---\n\nBody\n',
          ),
          (
            name: 'root sequence mixed with keys',
            source: '---\n- item\ntitle: Hi\n---\n\nBody\n',
          ),
          (
            name: 'unsupported double-quote escape',
            source: '---\ntitle: "bad \\x41"\n---\n\nBody\n',
          ),
          (
            name: 'surrogate unicode escape',
            source: '---\ntitle: "bad \\uD800"\n---\n\nBody\n',
          ),
          (
            name: 'reserved @ scalar starter',
            source: '---\na: @at\n---\n\nBody\n',
          ),
          (
            name: 'reserved backtick scalar starter',
            source: '---\na: `tick\n---\n\nBody\n',
          ),
          (
            name: 'reserved % scalar starter',
            source: '---\na: %pct\n---\n\nBody\n',
          ),
          (
            name: 'reserved @ key starter',
            source: '---\n@key: 1\n---\n\nBody\n',
          ),
          (
            name: 'reserved backtick key starter',
            source: '---\n`key: 1\n---\n\nBody\n',
          ),
          (
            name: 'leading %YAML directive',
            source: '---\n%YAML 1.2\ntitle: Hi\n---\n\nBody\n',
          ),
          (
            name: 'leading %TAG directive with colon',
            source:
                '---\n%TAG !e! tag:example.com,2000:app/\ntitle: Hi\n---\n\nBody\n',
          ),
        ];
        for (final ({String name, String source}) item in malformed) {
          final MarkdownDocument badDoc = engine.parse(item.source);
          expect(badDoc.frontmatter, isNotNull, reason: item.name);
          expect(badDoc.frontmatter!.entries, isEmpty, reason: item.name);
          expect(badDoc.frontmatter!.raw.trim(), isNotEmpty, reason: item.name);
        }
      },
    );

    test(
      'parses compact nested sequences and enforces alignment and maxStructuredDepth',
      () {
        // Mutation: remove the compact nested sequence branch in
        // `_parseSequenceItem` -> misparses `matrix` as `['- a']` and `people`
        // as a corrupt map key `'- name'`.
        const String compactSrc = '''
---
matrix:
  - - a
    - b
  - - c
people:
  - - name: Ada
      role: Lead
    - name: Grace
      role: Reviewer
block_in_compact:
  - - |
      line 1
      line 2
---

Body
''';
        final MarkdownDocument doc = engine.parse(compactSrc);
        expect(doc.frontmatter, isNotNull);
        expect(doc.frontmatter!['matrix'], <Object?>[
          <Object?>['a', 'b'],
          <Object?>['c'],
        ]);
        expect(doc.frontmatter!['people'], <Object?>[
          <Object?>[
            <String, Object?>{'name': 'Ada', 'role': 'Lead'},
            <String, Object?>{'name': 'Grace', 'role': 'Reviewer'},
          ],
        ]);
        expect(doc.frontmatter!['block_in_compact'], <Object?>[
          <Object?>['line 1\nline 2\n'],
        ]);

        // Misaligned continuation key under a compact nested sequence falls
        // back to empty entries.
        const String misaligned = '''
---
matrix:
  - - name: Ada
    role: Lead
---

Body
''';
        final MarkdownDocument misalignedDoc = engine.parse(misaligned);
        expect(misalignedDoc.frontmatter!.entries, isEmpty);

        // Depth 16 (root map + 15 nested compact sequences) parses; depth 17
        // (16 nested sequences) falls back to empty entries.
        final MarkdownDocument compactDepth16 = engine.parse(
          '---\nk:\n  ${'- ' * 15}ok\n---\n\nBody\n',
        );
        Object? node = compactDepth16.frontmatter!['k'];
        for (int i = 0; i < 15; i++) {
          expect(node, isA<List<Object?>>(), reason: 'depth ${i + 2}');
          node = (node! as List<Object?>).single;
        }
        expect(node, 'ok');

        final MarkdownDocument compactDepth17 = engine.parse(
          '---\nk:\n  ${'- ' * 16}too_deep\n---\n\nBody\n',
        );
        expect(compactDepth17.frontmatter!.entries, isEmpty);
      },
    );

    test('validates and parses single-line YAML flow arrays in one pass', () {
      // Mutation: escape backslashes inside single quotes in flow arrays or
      // accept unquoted mapping colons / post-quote trailing tokens ->
      // corrupts `paths` into one string or accepts `[name: Ada]` /
      // `["a" bad]`.
      const String flowValid = '''
---
paths: ['C:\\', 'D:\\']
quoted: ['it''s', "a \\"b\\"", 'a, b']
urls: [https://example.com, http://a.b:8080/x]
empty_arr: []
---

Body
''';
      final MarkdownDocument doc = engine.parse(flowValid);
      expect(doc.frontmatter!['paths'], <Object?>['C:\\', 'D:\\']);
      expect(doc.frontmatter!['quoted'], <Object?>["it's", 'a "b"', 'a, b']);
      expect(doc.frontmatter!['urls'], <Object?>[
        'https://example.com',
        'http://a.b:8080/x',
      ]);
      expect(doc.frontmatter!['empty_arr'], <Object?>[]);

      for (final ({String name, String source}) bad
          in <({String name, String source})>[
            (
              name: 'flow mapping in sequence',
              source: '---\nbad: [name: Ada]\n---\n\nBody\n',
            ),
            (
              name: 'post-quote trailing token',
              source: '---\nbad: ["a" bad]\n---\n\nBody\n',
            ),
            (
              name: 'quoted key flow mapping',
              source: '---\nbad: ["a": 1]\n---\n\nBody\n',
            ),
            (
              name: 'nested flow sequence',
              source: '---\nbad: [[1, 2]]\n---\n\nBody\n',
            ),
            (
              name: 'flow mapping item',
              source: '---\nbad: [{a: 1}]\n---\n\nBody\n',
            ),
            (
              name: 'anchor inside flow sequence',
              source: '---\nbad: [&a x]\n---\n\nBody\n',
            ),
            (
              name: 'unsupported escape in flow sequence',
              source: '---\nbad: ["\\x41"]\n---\n\nBody\n',
            ),
            (
              name: 'empty comma slot',
              source: '---\nbad: [a, , b]\n---\n\nBody\n',
            ),
            (
              name: 'reserved starter in flow sequence',
              source: '---\nbad: [@bad]\n---\n\nBody\n',
            ),
          ]) {
        final MarkdownDocument badDoc = engine.parse(bad.source);
        expect(badDoc.frontmatter!.entries, isEmpty, reason: bad.name);
      }
    });

    test(
      'covers block scalar indicators, nested sequence items, and maxFrontmatterEntries bounds',
      () {
        // Mutations that must fail this test:
        // (a) Drop `>+` chomp, explicit `|2`/`>2` indent, `moreIndented`
        //     preservation in folded scalars, or empty block scalar handling.
        // (b) Remove nested sequence / block scalar / flow array branches in
        //     `_parseSequenceItem`.
        // (c) Omit `maxFrontmatterEntries` cap or drop the parent key after
        //     children consume the budget.
        const String richBlocks = '''
---
folded_keep: >+
  first
  second

lit_indent: |2
    indented two
  flush
fold_indent: >2
    more indented
  plain one
  plain two
folded_code: >
  para one
  para two
    code 1
    code 2
  after
empty_clip: |
empty_keep: |+

seq_nested:
  -
    - x
    - y
  - |
    alpha
    beta
  - [1, 2]
---

Body
''';
        final MarkdownDocument doc = engine.parse(richBlocks);
        final Map<String, Object?> entries = doc.frontmatter!.entries;
        expect(entries['folded_keep'], 'first second\n\n');
        expect(entries['lit_indent'], '  indented two\nflush\n');
        expect(
          entries['fold_indent'],
          '  more indented\nplain one plain two\n',
        );
        expect(
          entries['folded_code'],
          'para one para two\n  code 1\n  code 2\nafter\n',
        );
        expect(entries['empty_clip'], '');
        expect(entries['empty_keep'], '\n');
        expect(entries['seq_nested'], <Object?>[
          <Object?>['x', 'y'],
          'alpha\nbeta\n',
          <Object?>[1, 2],
        ]);

        // Entry budget cap across flat keys and nested sequence items.
        final StringBuffer manyKeys = StringBuffer('---\n');
        for (int i = 0; i < 1030; i++) {
          manyKeys.writeln('k$i: $i');
        }
        manyKeys.writeln('---\n\nBody');
        final MarkdownDocument flatCap = engine.parse(manyKeys.toString());
        expect(flatCap.frontmatter!.entries.length, 1024);
        expect(flatCap.frontmatter!['k0'], 0);
        expect(flatCap.frontmatter!['k1023'], 1023);
        expect(flatCap.frontmatter!.entries.containsKey('k1024'), isFalse);

        final StringBuffer manyItems = StringBuffer('---\nitems:\n');
        for (int i = 0; i < 1030; i++) {
          manyItems.writeln('  - v$i');
        }
        manyItems.writeln('---\n\nBody');
        final MarkdownDocument seqCap = engine.parse(manyItems.toString());
        final List<Object?> items =
            seqCap.frontmatter!['items']! as List<Object?>;
        expect(items.length, 1023);
        expect(items.first, 'v0');
        expect(items.last, 'v1022');
      },
    );

    test(
      'enforces maxFrontmatterEntries on compact sequences, sequence flow arrays, and sequence mappings',
      () {
        // Mutation: set acceptFirst = true in _parseCompactSequence -> admits
        // 'a' past maxFrontmatterEntries as entry 1,025.
        // Arithmetic: 1,022 flat keys + 1 ('seq', #1,023) + 1 (outer '-',
        // #1,024) = 1,024; compact items 'a' (#1,025) and 'b' (#1,026) drop.
        final StringBuffer compact = StringBuffer('---\n');
        for (int i = 0; i < 1022; i++) {
          compact.writeln('k$i: $i');
        }
        compact.writeln('seq:\n  - - a\n    - b\n---\n\nBody');
        final MarkdownDocument compactDoc = engine.parse(compact.toString());
        expect(compactDoc.frontmatter!.entries.length, 1023);
        expect(compactDoc.frontmatter!['seq'], <Object?>[<Object?>[]]);

        // Mutation: bypass _budget.admitFlowItems(parsed) in _parseSequenceItem
        // -> keeps all 3 flow elements instead of capping at 1.
        // Arithmetic: 1,021 flat keys + 1 ('seq', #1,022) + 1 ('-', #1,023) +
        // 1 (flow item 1, #1,024) = 1,024; flow items 2 and 3 drop.
        final StringBuffer seqFlow = StringBuffer('---\n');
        for (int i = 0; i < 1021; i++) {
          seqFlow.writeln('k$i: $i');
        }
        seqFlow.writeln('seq:\n  - [1, 2, 3]\n---\n\nBody');
        final MarkdownDocument flowDoc = engine.parse(seqFlow.toString());
        expect(flowDoc.frontmatter!.entries.length, 1022);
        expect(flowDoc.frontmatter!['seq'], <Object?>[
          <Object?>[1],
        ]);

        // Mutation: set acceptFirstKey = true in _parseSequenceItem -> admits
        // 'k' past maxFrontmatterEntries as entry 1,025.
        // Arithmetic: 1,022 flat keys + 1 ('seq', #1,023) + 1 ('-', #1,024) =
        // 1,024; inline mapping key 'k' (#1,025) drops, leaving an empty map.
        final StringBuffer seqMap = StringBuffer('---\n');
        for (int i = 0; i < 1022; i++) {
          seqMap.writeln('k$i: $i');
        }
        seqMap.writeln('seq:\n  - k: 1\n---\n\nBody');
        final MarkdownDocument mapDoc = engine.parse(seqMap.toString());
        expect(mapDoc.frontmatter!.entries.length, 1023);
        expect(mapDoc.frontmatter!['seq'], <Object?>[<String, Object?>{}]);
      },
    );

    test('keeps non-finite YAML floats and large integers as text', () {
      // Mutation: fall back to double.tryParse on plain YAML scalars -> NaN
      // breaks document equality, 1e400 becomes Infinity, and JSON encoding
      // throws on non-finite values.
      const String src = '''
---
a: NaN
b: Infinity
c: 1e400
safe_int: 9007199254740991
unsafe_int: 9007199254740993
finite_float: 6.02e23
---

Body
''';
      final MarkdownDocument first = engine.parse(src);
      final MarkdownDocument second = engine.parse(src);
      expect(first, second);
      expect(first.hashCode, second.hashCode);

      final Map<String, Object?> entries = first.frontmatter!.entries;
      expect(entries['a'], 'NaN');
      expect(entries['b'], 'Infinity');
      expect(entries['c'], '1e400');
      expect(entries['safe_int'], isA<int>());
      expect(entries['safe_int'], 9007199254740991);
      expect(entries['unsafe_int'], '9007199254740993');
      expect(entries['finite_float'], 6.02e23);

      final Map<String, Object?> jsonMap = first.toJson();
      expect(() => jsonEncode(jsonMap), returnsNormally);
    });

    test('resolves YAML 1.2 core-schema scalars and flow budgets', () {
      // Mutation: check only lowercase 'true', 'false', and 'null' literals or
      // charge only mapping keys -> True, NULL, and 0o17 stay text, -0x1F
      // parses as an int, or flow arrays bypass maxFrontmatterEntries.
      const String src = '''
---
b_true: True
b_upper: TRUE
b_false: False
b_false_upper: FALSE
n_title: Null
n_upper: NULL
n_tilde: ~
n_lower: null
oct: 0o17
hex: 0x1F
signed_hex: -0x1F
plus_hex: +0x1F
signed_oct: -0o17
dot_inf: .inf
dot_nan: .nan
yes_word: Yes
mixed_bool: tRUE
tilde_word: ~approx
no_word: no
text_word: Text
foo_word: Foo
nil_word: nil
slash_path: /path
flow: [True, NULL, 0o17, -0x1F]
---

Body
''';
      final MarkdownDocument doc = engine.parse(src);
      final Map<String, Object?> entries = doc.frontmatter!.entries;
      expect(entries['b_true'], isTrue);
      expect(entries['b_upper'], isTrue);
      expect(entries['b_false'], isFalse);
      expect(entries['b_false_upper'], isFalse);
      expect(entries['n_title'], isNull);
      expect(entries['n_upper'], isNull);
      expect(entries['n_tilde'], isNull);
      expect(entries['n_lower'], isNull);
      expect(entries['oct'], 15);
      expect(entries['hex'], 31);
      expect(entries['signed_hex'], '-0x1F');
      expect(entries['plus_hex'], '+0x1F');
      expect(entries['signed_oct'], '-0o17');
      expect(entries['dot_inf'], '.inf');
      expect(entries['dot_nan'], '.nan');
      expect(entries['yes_word'], 'Yes');
      expect(entries['mixed_bool'], 'tRUE');
      // Mutation: match prefix char alone (~, n, T, F) in _resolveYamlScalar ->
      // coerces plain words ~approx, no, nil, Text, or Foo to null or bool.
      expect(entries['tilde_word'], '~approx');
      expect(entries['no_word'], 'no');
      expect(entries['text_word'], 'Text');
      expect(entries['foo_word'], 'Foo');
      expect(entries['nil_word'], 'nil');
      expect(entries['slash_path'], '/path');
      expect(entries['flow'], <Object?>[true, null, 15, '-0x1F']);

      final StringBuffer flowBudget = StringBuffer('---\n');
      for (int i = 0; i < 1020; i++) {
        flowBudget.writeln('k$i: $i');
      }
      flowBudget.writeln('arr: [1, 2, 3, 4, 5, 6]\n---\n\nBody');
      final MarkdownDocument capped = engine.parse(flowBudget.toString());
      expect(capped.frontmatter!['arr'], <Object?>[1, 2, 3]);

      // Mutation: return mutable slice from _FrontmatterBudget.admitFlowItems
      // -> mutating a whole or budget-cut flow array succeeds instead of
      // throwing UnsupportedError.
      expect(
        () => (entries['flow']! as List<Object?>).add('extra'),
        throwsUnsupportedError,
      );
      expect(
        () => (capped.frontmatter!['arr']! as List<Object?>).add(4),
        throwsUnsupportedError,
      );
    });

    test(
      '[difference: toml-frontmatter] parses structured TOML frontmatter tables, scalars, and arrays',
      () {
        // Mutation: skip header lines without '=' -> drops [owner] and flattens
        // name to the top-level map instead of nesting under owner.
        const String showcaseToml = '''
+++
title = "TOML frontmatter"
draft = false
tags = ["a", "b"]

[owner]
name = "Test"
+++

# TOML frontmatter

A document whose frontmatter is TOML.
''';
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(),
          const MarkdownOptions.extended(),
          const MarkdownOptions.github(),
        ]) {
          final MarkdownDocument doc = engine.parse(
            showcaseToml,
            options: options,
          );
          expect(doc.frontmatter, isNotNull);
          expect(doc.frontmatter!.format, 'toml');
          expect(doc.frontmatter!.entries.keys.toList(), <String>[
            'title',
            'draft',
            'tags',
            'owner',
          ]);
          expect(doc.frontmatter!.entries, <String, Object?>{
            'title': 'TOML frontmatter',
            'draft': false,
            'tags': <Object?>['a', 'b'],
            'owner': <String, Object?>{'name': 'Test'},
          });
        }
        // Mutation: enable frontmatter in `MarkdownOptions.githubComment()` ->
        // parses TOML frontmatter instead of returning null.
        expect(
          engine
              .parse(
                showcaseToml,
                options: const MarkdownOptions.githubComment(),
              )
              .frontmatter,
          isNull,
        );
      },
    );

    test('parses every TOML v1.0.0 construct with source order preserved', () {
      // Dotted keys (bare and quoted segments):
      // Mutation: keep dotted keys as a single flat key 'site.host'.
      const String dottedSrc = '''
+++
site.host = "example.com"
site."port.http" = 8080
'site'.tls.enabled = true
"" = "blank"
+++

Body
''';
      final MarkdownDocument dottedDoc = engine.parse(dottedSrc);
      expect(dottedDoc.frontmatter!.entries, <String, Object?>{
        'site': <String, Object?>{
          'host': 'example.com',
          'port.http': 8080,
          'tls': <String, Object?>{'enabled': true},
        },
        '': 'blank',
      });

      // Nested table path [a.b.c]:
      // Mutation: fail to split table header paths on unquoted dots.
      const String tablePathSrc = '''
+++
[a.b.c]
leaf = 42
+++

Body
''';
      expect(engine.parse(tablePathSrc).frontmatter!.entries, <String, Object?>{
        'a': <String, Object?>{
          'b': <String, Object?>{
            'c': <String, Object?>{'leaf': 42},
          },
        },
      });

      // Array of tables [[items]] repeated:
      // Mutation: treat [[items]] as [items] -> fails as duplicate table or
      // collapses into a single map.
      const String arrayOfTablesSrc = '''
+++
[[items]]
name = "alpha"
rank = 1

[[items]]
name = "beta"
rank = 2
+++

Body
''';
      expect(
        engine.parse(arrayOfTablesSrc).frontmatter!.entries,
        <String, Object?>{
          'items': <Object?>[
            <String, Object?>{'name': 'alpha', 'rank': 1},
            <String, Object?>{'name': 'beta', 'rank': 2},
          ],
        },
      );

      // Inline tables (including dotted keys inside and empty inline table):
      // Mutation: leave { ... } unparsed as a string or reject dotted keys
      // inside inline tables.
      const String inlineTableSrc = '''
+++
point = { x = 1, y = 2, meta.label = "origin" }
empty_inline = {}
+++

Body
''';
      expect(
        engine.parse(inlineTableSrc).frontmatter!.entries,
        <String, Object?>{
          'point': <String, Object?>{
            'x': 1,
            'y': 2,
            'meta': <String, Object?>{'label': 'origin'},
          },
          'empty_inline': <String, Object?>{},
        },
      );

      // Multi-line array with comments and a trailing comma:
      // Mutation: parse line-by-line or reject a trailing comma before ']'.
      const String multilineArraySrc = '''
+++
items = [
  # leading array comment
  "first",
  "second", # trailing item comment
]
+++

Body
''';
      expect(engine.parse(multilineArraySrc).frontmatter!['items'], <Object?>[
        'first',
        'second',
      ]);

      // Multi-line basic (""") and multi-line literal (''') strings:
      // Mutation: keep the immediate newline after """/''', fail to trim
      // whitespace after a line-ending backslash in """, or unescape '''.
      const String multilineStringsSrc =
          '+++\n'
          'ml_basic = """\n'
          'line one\n'
          'line \\\n'
          '   two "quoted""""\n'
          "ml_literal = '''\n"
          'C:\\raw\\path\n'
          "second 'quote''''\n"
          '+++\n\nBody\n';
      final Map<String, Object?> mlEntries = engine
          .parse(multilineStringsSrc)
          .frontmatter!
          .entries;
      expect(mlEntries['ml_basic'], 'line one\nline two "quoted"');
      expect(mlEntries['ml_literal'], "C:\\raw\\path\nsecond 'quote'");

      // Up to two quotes may sit against a closing delimiter.
      final Map<String, Object?> closerEntries = engine
          .parse('+++\nb = """x"""""\nl = \'\'\'x\'\'\'\'\'\n+++\n\nBody\n')
          .frontmatter!
          .entries;
      expect(closerEntries, <String, Object?>{'b': 'x""', 'l': "x''"});

      // Basic string escapes including \uXXXX and \UXXXXXXXX:
      // Mutation: omit \b, \f, \uXXXX, or \UXXXXXXXX decoding in basic strings.
      const String escapesSrc =
          '+++\n'
          'escaped = "\\b\\t\\n\\f\\r\\"\\\\\\u0041\\U0001F680"\n'
          '+++\n\nBody\n';
      expect(
        engine.parse(escapesSrc).frontmatter!['escaped'],
        '\b\t\n\f\r"\\A\u{1F680}',
      );

      // Underscored decimal, radix-prefixed integers, and scientific or
      // negative floats:
      // Mutation: pass 1_000 directly to int.tryParse, omit 0x/0o/0b radix
      // handling, or drop exponent/negative float parsing.
      const String numbersSrc = '''
+++
thousand = 1_000
hex = 0xFF
oct = 0o755
bin = 0b1010
avogadro = 6.02e23
neg_half = -0.5
under_float = 1_000.25
+++

Body
''';
      final Map<String, Object?> numEntries = engine
          .parse(numbersSrc)
          .frontmatter!
          .entries;
      expect(numEntries['thousand'], 1000);
      expect(numEntries['hex'], 255);
      expect(numEntries['oct'], 493);
      expect(numEntries['bin'], 10);
      expect(numEntries['avogadro'], 6.02e23);
      expect(numEntries['neg_half'], -0.5);
      expect(numEntries['under_float'], 1000.25);

      // RFC 3339 date-time forms kept as source text:
      // Mutation: reject unquoted date-times or split space-delimited
      // date-times at the space between date and time.
      const String datesSrc = '''
+++
odt = 1979-05-27T07:32:00-08:00
odt_space = 1979-05-27 07:32:00Z
ldt = 1979-05-27T00:32:00.999999
ld = 1979-05-27
lt = 07:32:00
+++

Body
''';
      final Map<String, Object?> dateEntries = engine
          .parse(datesSrc)
          .frontmatter!
          .entries;
      expect(dateEntries['odt'], '1979-05-27T07:32:00-08:00');
      expect(dateEntries['odt_space'], '1979-05-27 07:32:00Z');
      expect(dateEntries['ldt'], '1979-05-27T00:32:00.999999');
      expect(dateEntries['ld'], '1979-05-27');
      expect(dateEntries['lt'], '07:32:00');

      // Trailing comments on key-value lines and table headers:
      // Mutation: fail to strip '#' comments outside strings or strip '#'
      // inside quoted strings.
      const String commentsSrc = '''
+++
# leading comment
label = "a # b" # trailing comment
[meta] # table header comment
count = 5 # numeric comment
+++

Body
''';
      expect(engine.parse(commentsSrc).frontmatter!.entries, <String, Object?>{
        'label': 'a # b',
        'meta': <String, Object?>{'count': 5},
      });
    });

    test('returns empty entries and preserves raw on invalid TOML inputs', () {
      // Mutation A: fall back to text for an unrecognised value -> accepts
      // bareword, True, +0x1, 01, or 1__0.
      // Mutation B: last definition wins -> accepts duplicate keys, [a] twice,
      // a = 1 then [a], or extending inline tables and static arrays.
      final String valid16Key = List<String>.generate(
        16,
        (int i) => 'k${i + 1}',
      ).join('.');
      final MarkdownDocument depth16Doc = engine.parse(
        '+++\n$valid16Key = 1\n+++\n\nBody\n',
      );
      expect(depth16Doc.frontmatter!.entries, isNotEmpty);

      final String invalid17Key = List<String>.generate(
        17,
        (int i) => 'k${i + 1}',
      ).join('.');

      // Sixteen levels parse through every container form: a header path, an
      // array of tables (the array and its element are one level each),
      // nested arrays and nested inline tables. One level more is invalid.
      String keyPath(int segments) =>
          List<String>.generate(segments, (int i) => 'k${i + 1}').join('.');
      String nestedArray(int depth) => '${'[' * depth}1${']' * depth}';
      String nestedInline(int depth) =>
          '${'{ k = ' * (depth - 1)}{ k = 1${' }' * depth}';
      final List<String> depth16Bodies = <String>[
        '[${keyPath(15)}]\nx = 1',
        '[[${keyPath(14)}]]\nx = 1',
        'a = ${nestedArray(15)}',
        'a = ${nestedInline(15)}',
      ];
      for (final String body in depth16Bodies) {
        final MarkdownDocument doc = engine.parse('+++\n$body\n+++\n\nBody\n');
        expect(doc.frontmatter!.entries, isNotEmpty, reason: body);
      }

      final List<({String name, String body})> invalidCases =
          <({String name, String body})>[
            (name: 'unquoted bareword', body: 'a = bareword'),
            (name: 'capitalized True', body: 'a = True'),
            (name: 'signed hex integer', body: 'a = +0x1'),
            (name: 'leading zero integer', body: 'a = 01'),
            (name: 'double underscore integer', body: 'a = 1__0'),
            (name: 'duplicate key', body: 'a = 1\na = 2'),
            (name: 'duplicate table header', body: '[a]\nx = 1\n[a]\ny = 2'),
            (name: 'scalar redefined as table', body: 'a = 1\n[a]\nx = 2'),
            (
              name: 'dotted key table reopened by header',
              body: 'a.b = 1\n[a]\nc = 2',
            ),
            (
              name: 'header table extended by dotted key from parent',
              body: '[a.b]\nx = 1\n[a]\nb.y = 2',
            ),
            (
              name: 'inline table extended by header',
              body: 'a = { x = 1 }\n[a.b]\ny = 2',
            ),
            (
              name: 'inline table extended by dotted key',
              body: 'a = { x = 1 }\na.y = 2',
            ),
            (name: 'inline table trailing comma', body: 'a = { x = 1, }'),
            (
              name: 'static array extended by array of tables',
              body: 'items = [{ x = 1 }]\n[[items]]\nx = 2',
            ),
            (name: 'unterminated basic string', body: 'a = "unterminated'),
            (name: 'unterminated multiline string', body: 'a = """unclosed'),
            (name: 'bad escape sequence', body: r'a = "bad \q escape"'),
            (name: 'surrogate unicode escape', body: r'a = "\uD800"'),
            (name: '17-deep dotted key', body: '$invalid17Key = 1'),
            (
              name: 'integer above signed 64-bit max',
              body: 'a = 9223372036854775808',
            ),
            (name: 'invalid calendar date', body: 'd = 2021-02-29'),
            (name: '17-deep table header', body: '[${keyPath(16)}]\nx = 1'),
            (
              name: '17-deep array of tables',
              body: '[[${keyPath(15)}]]\nx = 1',
            ),
            (name: '17-deep array', body: 'a = ${nestedArray(16)}'),
            (name: '17-deep inline table', body: 'a = ${nestedInline(16)}'),
            (name: 'six-quote basic closer', body: 'a = """x""""""'),
            (name: 'six-quote literal closer', body: "a = '''x''''''"),
            (name: 'escape above U+10FFFF', body: r'a = "\U00110000"'),
            (name: 'surrogate long escape', body: r'a = "\U0000D800"'),
          ];

      for (final ({String name, String body}) c in invalidCases) {
        final MarkdownDocument doc = engine.parse(
          '+++\n${c.body}\n+++\n\nBody\n',
        );
        expect(doc.frontmatter, isNotNull, reason: c.name);
        expect(doc.frontmatter!.format, 'toml', reason: c.name);
        expect(doc.frontmatter!.entries, isEmpty, reason: c.name);
        expect(doc.frontmatter!.raw, c.body, reason: c.name);
      }
    });

    test(
      'shares maxFrontmatterEntries budget across TOML keys, arrays, and arrays of tables',
      () {
        // Mutation A: charge only keys -> admits all 1,030 array elements and
        // all 1,030 empty [[items]] tables.
        // Mutation B: apply a TOML-only cap that fails the block -> returns
        // empty entries instead of keeping the first 1,024 entries.
        final StringBuffer manyKeys = StringBuffer('+++\n');
        for (int i = 0; i < 1025; i++) {
          manyKeys.writeln('k$i = $i');
        }
        manyKeys.writeln('+++\n\nBody');
        final MarkdownDocument keysDoc = engine.parse(manyKeys.toString());
        expect(keysDoc.frontmatter!.entries.length, 1024);
        expect(keysDoc.frontmatter!['k0'], 0);
        expect(keysDoc.frontmatter!['k1023'], 1023);
        expect(keysDoc.frontmatter!.entries.containsKey('k1024'), isFalse);

        // 2 preceding keys ('k0', 'k1') + 'arr' key = 3 keys charged before
        // array elements, leaving 1,024 - 3 = 1,021 elements kept.
        final StringBuffer arrayBuf = StringBuffer(
          '+++\nk0 = "a"\nk1 = "b"\narr = [',
        );
        for (int i = 0; i < 1030; i++) {
          if (i > 0) {
            arrayBuf.write(', ');
          }
          arrayBuf.write(i);
        }
        arrayBuf.writeln(']\n+++\n\nBody');
        final MarkdownDocument arrayDoc = engine.parse(arrayBuf.toString());
        final List<Object?> keptArray =
            arrayDoc.frontmatter!['arr']! as List<Object?>;
        expect(keptArray.length, 1021);
        expect(keptArray.first, 0);
        expect(keptArray.last, 1020);

        // 1,030 empty [[items]] headers: 'items' key charges 1, keeping 1,023
        // table elements.
        final StringBuffer emptyAotBuf = StringBuffer('+++\n');
        for (int i = 0; i < 1030; i++) {
          emptyAotBuf.writeln('[[items]]');
        }
        emptyAotBuf.writeln('+++\n\nBody');
        final MarkdownDocument emptyAotDoc = engine.parse(
          emptyAotBuf.toString(),
        );
        final List<Object?> emptyAotItems =
            emptyAotDoc.frontmatter!['items']! as List<Object?>;
        expect(emptyAotItems.length, 1023);

        // 1,030 [[items]] headers each with one key: 'items' charges #1, tables
        // 0..510 charge 2 each (#2..#1023), table 511 charges #1024 with its
        // inner key skipped (#1025), and tables 512..1029 are skipped.
        final StringBuffer keyedAotBuf = StringBuffer('+++\n');
        for (int i = 0; i < 1030; i++) {
          keyedAotBuf
            ..writeln('[[items]]')
            ..writeln('n = $i');
        }
        keyedAotBuf.writeln('+++\n\nBody');
        final MarkdownDocument keyedAotDoc = engine.parse(
          keyedAotBuf.toString(),
        );
        final List<Object?> keyedAotItems =
            keyedAotDoc.frontmatter!['items']! as List<Object?>;
        expect(keyedAotItems.length, 512);
        expect(keyedAotItems.first, <String, Object?>{'n': 0});
        expect(keyedAotItems[510], <String, Object?>{'n': 510});
        expect(keyedAotItems[511], <String, Object?>{});

        // Entries refused by the budget keep their names, so repeating a key
        // or a table past the budget still makes the block invalid, while a
        // new table past the budget is skipped and the block stays valid.
        String pastBudget(String tail) {
          final StringBuffer buf = StringBuffer('+++\n');
          for (int i = 0; i < 1024; i++) {
            buf.writeln('k$i = $i');
          }
          buf
            ..writeln(tail)
            ..writeln('+++\n\nBody');
          return buf.toString();
        }

        final MarkdownDocument skippedDoc = engine.parse(
          pastBudget('[t]\nx = 1\n[t.u]\ny = 2'),
        );
        expect(skippedDoc.frontmatter!.entries.length, 1024);
        expect(skippedDoc.frontmatter!.entries.containsKey('t'), isFalse);
        for (final String repeat in <String>[
          'dup = 1\ndup = 2',
          '[t]\n[t]',
          '[t.u]\n[t]\n[t]',
        ]) {
          final MarkdownDocument doc = engine.parse(pastBudget(repeat));
          expect(doc.frontmatter!.entries, isEmpty, reason: repeat);
          expect(doc.frontmatter!.raw, endsWith(repeat), reason: repeat);
        }
      },
    );

    test(
      'keeps non-finite TOML floats and integers beyond 53 bits as text',
      () {
        // Mutation: return double.parse unchecked -> NaN breaks document
        // equality and jsonEncode throws on non-finite floats.
        const String src = '''
+++
a = inf
b = nan
c = -inf
d = 1e400
safe_int = 9007199254740991
unsafe_int = 9007199254740993
+++

Body
''';
        final MarkdownDocument first = engine.parse(src);
        final MarkdownDocument second = engine.parse(src);
        expect(first, second);
        expect(first.hashCode, second.hashCode);

        final Map<String, Object?> entries = first.frontmatter!.entries;
        expect(entries['a'], 'inf');
        expect(entries['b'], 'nan');
        expect(entries['c'], '-inf');
        expect(entries['d'], '1e400');
        expect(entries['safe_int'], isA<int>());
        expect(entries['safe_int'], 9007199254740991);
        expect(entries['unsafe_int'], '9007199254740993');

        final Map<String, Object?> jsonMap = first.toJson();
        expect(() => jsonEncode(jsonMap), returnsNormally);
      },
    );

    test('parses empty TOML frontmatter and frontmatter-only documents', () {
      final MarkdownDocument emptyOnly = engine.parse('+++\n+++');
      expect(emptyOnly.frontmatter, isNotNull);
      expect(emptyOnly.frontmatter!.format, 'toml');
      expect(emptyOnly.frontmatter!.raw, '');
      expect(emptyOnly.frontmatter!.entries, isEmpty);
      expect(emptyOnly.blocks.single, isA<FrontmatterNode>());
      expect(emptyOnly.toHtml(), '');

      final MarkdownDocument keyedOnly = engine.parse(
        '+++\ntitle = "Only"\n+++',
      );
      expect(keyedOnly.frontmatter, isNotNull);
      expect(keyedOnly.frontmatter!.entries, <String, Object?>{
        'title': 'Only',
      });
      expect(keyedOnly.blocks.single, isA<FrontmatterNode>());
      expect(keyedOnly.toHtml(), '');
    });

    test(
      'keeps TOML tables open until the end of the block and deep-freezes once',
      () {
        // Mutation: freeze a table as soon as its header section ends ->
        // reopening super-table [a] after [a.b] or adding [items.sub] under
        // [[items]] throws or drops entries.
        const String reopenSrc = '''
+++
[a.b]
x = 1

[a]
y = 2

[[items]]
n = 1

[items.sub]
k = 2
+++

Body
''';
        final MarkdownDocument doc = engine.parse(reopenSrc);
        final Map<String, Object?> entries = doc.frontmatter!.entries;
        expect(entries['a'], <String, Object?>{
          'b': <String, Object?>{'x': 1},
          'y': 2,
        });
        expect(entries['items'], isA<List<Object?>>());
        final List<Object?> items = entries['items']! as List<Object?>;
        expect(items, <Object?>[
          <String, Object?>{
            'n': 1,
            'sub': <String, Object?>{'k': 2},
          },
        ]);
        expect(items.single, isA<Map<String, Object?>>());
        final Map<String, Object?> firstItem =
            items.single! as Map<String, Object?>;

        expect(() => entries['extra'] = 1, throwsUnsupportedError);
        expect(() => items.add('extra'), throwsUnsupportedError);
        expect(() => firstItem['extra'] = 2, throwsUnsupportedError);
        expect(
          () => (firstItem['sub']! as Map<String, Object?>)['extra'] = 3,
          throwsUnsupportedError,
        );
        expect(
          () => (entries['a']! as Map<String, Object?>)['extra'] = 4,
          throwsUnsupportedError,
        );
      },
    );

    test('parses footnotes, repeated refs, and skips unused definitions', () {
      final String source = File(
        '$root/extensions/footnotes.md',
      ).readAsStringSync();
      final MarkdownDocument doc = engine.parse(source);

      final FootnoteSectionNode? section = doc.blocks
          .whereType<FootnoteSectionNode>()
          .firstOrNull;
      expect(section, isNotNull);
      expect(section!.definitions.length, 3);
      expect(
        section.definitions.map((FootnoteDefinitionNode d) => d.label),
        <String>['1', 'details', 'shared'],
      );
      expect(section.definitions[2].referenceCount, 2);
      expect(doc.footnotes.length, 4);
      expect(doc.footnotes.last.label, 'unused');
      expect(doc.footnotes.last.index, 0);
      expect(doc.toHtml(), isNot(contains('Unused footnote definition')));
      expect(doc.toHtml(), contains('Unmatched reference[^missing]'));
    });

    test(
      'parses consecutive numeric and named footnote definitions without blank lines',
      () {
        const String source = '''
markdown_engine compiles Mermaid diagrams into native vector bytecode[^1] and supports named references[^note].

[^1]: Powered by `pele_dart` and `vector_graphics_compiler`.
[^note]: Footnote definitions are collected and numbered at the bottom of the rendered document.
''';
        final MarkdownDocument doc = engine.parse(
          source,
          options: const MarkdownOptions.extended(),
        );

        final FootnoteSectionNode? section = doc.blocks
            .whereType<FootnoteSectionNode>()
            .firstOrNull;
        expect(section, isNotNull);
        expect(
          section!.definitions.map((FootnoteDefinitionNode d) => d.label),
          <String>['1', 'note'],
        );
        expect(
          section.definitions.map((FootnoteDefinitionNode d) => d.index),
          <int>[1, 2],
        );
        expect(
          section.definitions.first.toPlainText(),
          isNot(contains('[^note]:')),
        );
        final String html = doc.toHtml();
        expect(html, contains('id="fnref-1"'));
        expect(html, contains('id="fnref-note"'));
        expect(html, contains('id="fn-1"'));
        expect(html, contains('id="fn-note"'));
        expect(html, isNot(contains('[^note]')));
      },
    );

    test(
      'opens footnote definitions immediately after paragraphs, blockquotes, and lists',
      () {
        const String afterPara = '''
Paragraph text[^p1].
[^p1]: Immediate footnote after paragraph.
''';
        final MarkdownDocument paraDoc = engine.parse(afterPara);
        final FootnoteSectionNode? paraSec = paraDoc.blocks
            .whereType<FootnoteSectionNode>()
            .firstOrNull;
        expect(paraSec, isNotNull);
        expect(
          paraSec!.definitions.map((FootnoteDefinitionNode d) => d.label),
          <String>['p1'],
        );
        expect(paraDoc.toHtml(), isNot(contains('[^p1]')));

        const String afterQuote = '''
> Quoted text[^q1].
[^q1]: Immediate footnote after blockquote.
''';
        final MarkdownDocument quoteDoc = engine.parse(afterQuote);
        expect(
          quoteDoc.blocks
              .whereType<FootnoteSectionNode>()
              .single
              .definitions
              .single
              .label,
          'q1',
        );
        expect(quoteDoc.toHtml(), isNot(contains('[^q1]')));

        const String afterList = '''
- List item[^l1].
[^l1]: Immediate footnote after list item.
''';
        final MarkdownDocument listDoc = engine.parse(afterList);
        expect(
          listDoc.blocks
              .whereType<FootnoteSectionNode>()
              .single
              .definitions
              .single
              .label,
          'l1',
        );
        expect(listDoc.toHtml(), isNot(contains('[^l1]')));
      },
    );

    test(
      'keeps lazy multi-line footnote continuation before consecutive definition',
      () {
        const String source = '''
Here is a simple footnote[^1]. A footnote can also have multiple lines[^2].

[^1]: My reference.
[^2]: To add line breaks within a footnote, add 2 spaces to the end of a line.  
This is a second line.
[^3]: Trailing unused note.
''';
        final MarkdownDocument doc = engine.parse(
          source,
          options: const MarkdownOptions.gfm(),
        );
        final FootnoteSectionNode section = doc.blocks
            .whereType<FootnoteSectionNode>()
            .single;
        expect(
          section.definitions.map((FootnoteDefinitionNode d) => d.label),
          <String>['1', '2'],
        );
        expect(
          section.definitions[1].toPlainText(),
          contains('This is a second line.'),
        );
        expect(
          doc.footnotes.map((FootnoteDefinitionNode d) => d.label),
          <String>['1', '2', '3'],
        );
      },
    );

    test(
      'preserves CommonMark literal text when footnotes option is disabled',
      () {
        const String source = '''
Paragraph text[^1].
[^1]: Should remain plain text in CommonMark mode.
''';
        final MarkdownDocument doc = engine.parse(
          source,
          options: const MarkdownOptions.commonMark(),
        );
        expect(doc.blocks.whereType<FootnoteSectionNode>(), isEmpty);
        expect(doc.footnotes, isEmpty);
        expect(doc.toHtml(), contains('[^1]: Should remain plain text'));
      },
    );

    test('parses PHP Extra definition lists with multi-paragraph bodies', () {
      final String source = File(
        '$root/extensions/definition_lists.md',
      ).readAsStringSync();
      final MarkdownDocument doc = engine.parse(source);

      final List<DefinitionListNode> lists = doc.blocks
          .whereType<DefinitionListNode>()
          .toList();
      expect(lists.length, 1);
      expect(lists.first.groups.length, 3);
      expect(lists.first.groups[0].definitions.length, 2);
      expect(lists.first.groups[1].definitions.first.length, 2);
      expect(doc.toHtml(), contains('<dl>'));
      expect(doc.toHtml(), contains('<dt><code>MarkdownOptions</code></dt>'));
    });

    test(
      'parses inline and display math while leaving currency amounts literal',
      () {
        final String source = File(
          '$root/extensions/math.md',
        ).readAsStringSync();
        final MarkdownDocument doc = engine.parse(source);

        final ParagraphNode firstPara = doc.blocks[0] as ParagraphNode;
        final List<MathInlineNode> inlineMaths = firstPara.children
            .whereType<MathInlineNode>()
            .toList();
        expect(inlineMaths.length, 2);
        expect(inlineMaths[0].latex, 'E = mc^2');

        final ParagraphNode currencyPara = doc.blocks[1] as ParagraphNode;
        expect(currencyPara.children.whereType<MathInlineNode>(), isEmpty);
        expect(currencyPara.toPlainText(), contains(r'$5 and $10 or $4.99'));
        expect(currencyPara.toPlainText(), contains(r'escaped $x$'));

        final List<MathBlockNode> blockMaths = doc.blocks
            .whereType<MathBlockNode>()
            .toList();
        expect(blockMaths.length, 1);
        expect(
          blockMaths.first.latex,
          r'\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}',
        );

        final BlockQuoteNode quote = doc.blocks
            .whereType<BlockQuoteNode>()
            .single;
        expect(
          quote.children.whereType<MathBlockNode>().single.latex,
          r'a^2 + b^2 = c^2',
        );
      },
    );

    // Mutation: swap the bodies of `readsBackslashForms` and
    // `readsGithubForms` in `options.dart`.
    test('reads each math form under each math syntax', () {
      final String source = File(
        '$root/extensions/math_syntaxes.md',
      ).readAsStringSync();
      String m(String latex) =>
          '<span class="math math-inline">\$$latex\$</span>';
      String d(String latex) =>
          '<div class="math math-display">\$\$\n$latex\n\$\$</div>';
      const String integral = r'\int_0^1 x\,dx';
      const String euler = r'e^{i\pi} + 1 = 0';
      const String sum = r'\sum_{k=1}^n k';
      // One row per block, one column per syntax: engine, github, both.
      final List<List<String>> rows = <List<String>>[
        <String>[
          '<p>Inline dollar ${m('x^2')} and paren ${m('y^2')} forms.</p>',
          '<p>Inline dollar ${m('x^2')} and paren (y^2) forms.</p>',
          '<p>Inline dollar ${m('x^2')} and paren ${m('y^2')} forms.</p>',
        ],
        <String>[
          '<p>Inline double dollar \$${m(r'a + b$')} and backtick '
              '${m('`c + d`')} forms.</p>',
          '<p>Inline double dollar ${m('a + b')} and backtick '
              '${m('c + d')} forms.</p>',
          '<p>Inline double dollar ${m('a + b')} and backtick '
              '${m('c + d')} forms.</p>',
        ],
        <String>[d(integral), '<p>[\n\\int_0^1 x,dx\n]</p>', d(integral)],
        <String>[
          '<pre><code class="language-math">$euler\n</code></pre>',
          d(euler),
          d(euler),
        ],
        <String>[d(sum), d(sum), d(sum)],
        List<String>.filled(
          3,
          '<p>A dollar span holding a paren pair ${m(r'p \(q\) r')}.</p>',
        ),
        List<String>.filled(
          3,
          '<p>A dollar span that closes inside a paren pair '
          '${m(r's \(t')} u).</p>',
        ),
        <String>[
          '<p>A paren pair holding a dollar span ${m(r'v $w')} z\$.</p>',
          '<p>A paren pair holding a dollar span (v ${m(r'w\) z')}.</p>',
          '<p>A paren pair holding a dollar span (v ${m(r'w\) z')}.</p>',
        ],
        <String>[
          '<p>A paren pair around a code span ${m('m `n` o')}.</p>',
          '<p>A paren pair around a code span (m <code>n</code> o).</p>',
          '<p>A paren pair around a code span (m <code>n</code> o).</p>',
        ],
        <String>[
          '<p>A paren pair in link text '
              '<a href="https://example.org">${m('k')}</a>.</p>',
          '<p>A paren pair in link text '
              '<a href="https://example.org">(k)</a>.</p>',
          '<p>A paren pair in link text '
              '<a href="https://example.org">(k)</a>.</p>',
        ],
        <String>[
          '<p>A paren pair across emphasis *e ${m('f* g')}.</p>',
          '<p>A paren pair across emphasis <em>e (f</em> g).</p>',
          '<p>A paren pair across emphasis *e ${m('f* g')}.</p>',
        ],
        <String>[
          '<p>A paren pair across a line break ${m('a\nb')}.</p>',
          '<p>A paren pair across a line break (a\nb).</p>',
          '<p>A paren pair across a line break ${m('a\nb')}.</p>',
        ],
        List<String>.filled(3, '<p>Inline brackets a [x] b.</p>'),
        List<String>.filled(3, r'<p>Escaped delimiters $5$ and \(6\).</p>'),
        <String>[
          '<p>An empty pair (  ) and a nested opener (g ${m('h')}.</p>',
          '<p>An empty pair (  ) and a nested opener (g ( h).</p>',
          '<p>An empty pair (  ) and a nested opener (g ${m('h')}.</p>',
        ],
        <String>[
          '<p>Currency ${m(r'5 and $10, $')}y\$\$.</p>',
          '<p>Currency \$5 and ${m('10, ')}\$y\$\$.</p>',
          '<p>Currency \$5 and ${m('10, ')}\$y\$\$.</p>',
        ],
      ];
      const List<MarkdownMathSyntax> syntaxes = <MarkdownMathSyntax>[
        MarkdownMathSyntax.engine,
        MarkdownMathSyntax.github,
        MarkdownMathSyntax.both,
      ];
      for (int col = 0; col < syntaxes.length; col++) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: MarkdownOptions(mathSyntax: syntaxes[col]),
        );
        expect(doc.blocks, hasLength(rows.length), reason: syntaxes[col].name);
        for (int row = 0; row < rows.length; row++) {
          expect(
            MarkdownDocument(
              blocks: <MarkdownBlockNode>[doc.blocks[row]],
              source: source,
            ).toHtml().trim(),
            rows[row][col],
            reason: '${syntaxes[col].name} block $row',
          );
        }
      }
    });

    test(
      'parses sub, sup, highlight, strike without interference, smart punctuation, and emoji',
      () {
        final String source = File(
          '$root/extensions/formatting.md',
        ).readAsStringSync();
        final MarkdownDocument doc = engine.parse(source);

        final ParagraphNode p1 = doc.blocks[0] as ParagraphNode;
        expect(p1.children.whereType<SubscriptNode>().length, 1);
        expect(p1.children.whereType<SuperscriptNode>().length, 1);
        expect(p1.children.whereType<HighlightNode>().length, 1);
        expect(p1.children.whereType<StrikethroughNode>().length, 1);

        final String html = doc.toHtml();
        expect(html, contains('H<sub>2</sub>O'));
        expect(html, contains('x<sup>2</sup>'));
        expect(html, contains('<mark>highlighted text</mark>'));
        expect(html, contains('<del>struck text</del>'));
        expect(html, contains('\u2013'));
        expect(html, contains('\u2014'));
        expect(html, contains('\u2026'));
        expect(html, contains('\u201Csmart quotes\u201D'));
        expect(html, contains('\u{1F680}'));
        expect(html, contains('href="https://example.com/docs"'));
        expect(html, contains('href="http://www.example.org"'));
      },
    );

    test('generates deduplicated UTF-8 heading slugs and document outline', () {
      final String source = File(
        '$root/extensions/heading_slugs.md',
      ).readAsStringSync();
      final MarkdownDocument doc = engine.parse(
        source,
        options: const MarkdownOptions.gfm(),
      );

      expect(doc.outline.length, 7);
      expect(
        doc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
        <String>[
          'overview',
          'overview-1',
          'overview-2',
          'api-reference-markdownengineparse',
          'getting-started--step-1',
          'café--résumé-utf-8-headings',
          '---leading-and-trailing---',
        ],
      );
      expect(doc.outline.first.line, 1);
    });

    test('parses all 7 HTML block conditions cleanly', () {
      final String source = File(
        '$root/extensions/html_blocks.md',
      ).readAsStringSync();
      final MarkdownDocument doc = engine.parse(
        source,
        options: const MarkdownOptions.commonMark(),
      );
      expect(doc.blocks.whereType<HtmlBlockNode>().length, 8);
      expect(doc.blocks.whereType<ParagraphNode>().length, 1);
    });

    test('parses extended block and inline AST containers', () {
      const String richSource = '''
# Custom Heading {#custom-id}

<details open>
<summary>Toggle **details**</summary>

Hidden paragraph.

</details>

<figure>

![Light](https://example.com/light.png)

<figcaption>Diagram caption</figcaption>

</figure>

<div align="center">

Centered block text.

</div>

Press <kbd>Cmd+K</kbd> for HTML and <a id="jump"></a><br />
<picture><source media="(prefers-color-scheme: dark)" srcset="https://example.com/dark.png"><img src="https://example.com/light2.png" alt="Theme logo"></picture>

*[HTML]: HyperText Markup Language
''';
      final MarkdownDocument doc = engine.parse(richSource);
      final HeadingNode heading = doc.blocks.whereType<HeadingNode>().single;
      expect(heading.explicitId, 'custom-id');
      expect(heading.slug, 'custom-id');

      final DetailsBlockNode details = doc.blocks
          .whereType<DetailsBlockNode>()
          .single;
      expect(details.initiallyOpen, isTrue);
      expect(details.summary, 'Toggle details');
      expect(details.children.length, 1);

      final FigureBlockNode figure = doc.blocks
          .whereType<FigureBlockNode>()
          .single;
      expect(figure.caption, 'Diagram caption');
      expect(figure.children.length, 1);

      final AlignedBlockNode aligned = doc.blocks
          .whereType<AlignedBlockNode>()
          .single;
      expect(aligned.alignment, TableAlignment.center);

      final ParagraphNode inlinePara = doc.blocks
          .whereType<ParagraphNode>()
          .single;
      expect(inlinePara.children.whereType<KbdInlineNode>().length, 1);
      expect(
        inlinePara.children.whereType<AbbrInlineNode>().single.title,
        'HyperText Markup Language',
      );
      expect(
        inlinePara.children.whereType<AnchorInlineNode>().single.id,
        'jump',
      );
      expect(inlinePara.children.whereType<InlineBreakNode>().length, 1);
      final PictureInlineNode pic = inlinePara.children
          .whereType<PictureInlineNode>()
          .single;
      expect(pic.lightSource, 'https://example.com/light2.png');
      expect(pic.darkSource, 'https://example.com/dark.png');
      expect(
        doc.remoteImageAddresses,
        containsAll(<String>[
          'https://example.com/light.png',
          'https://example.com/light2.png',
          'https://example.com/dark.png',
        ]),
      );
    });
  });

  group('Default math & LaTeX delimiters', () {
    const MarkdownEngine defaultEngine = MarkdownEngine();

    test(
      'parses inline \$...\$ and \\(...\\) out of the box with exact UTF-16 spans',
      () {
        const String src =
            r'Rocket 🚀 $E = mc^2$ and \( a^2 + b^2 = c^2 \) and *\(x_i\)*';
        final MarkdownDocument doc = defaultEngine.parse(src);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;

        final List<MathInlineNode> inlineMaths = <MathInlineNode>[];
        for (final MarkdownInlineNode node in para.children) {
          if (node is MathInlineNode) {
            inlineMaths.add(node);
          } else if (node is EmphasisNode) {
            inlineMaths.addAll(node.children.whereType<MathInlineNode>());
          }
        }
        expect(inlineMaths.length, 3);
        expect(inlineMaths[0].latex, 'E = mc^2');
        expect(
          src.substring(
            inlineMaths[0].span.startOffset,
            inlineMaths[0].span.endOffset,
          ),
          r'$E = mc^2$',
        );
        expect(inlineMaths[1].latex, 'a^2 + b^2 = c^2');
        expect(
          src.substring(
            inlineMaths[1].span.startOffset,
            inlineMaths[1].span.endOffset,
          ),
          r'\( a^2 + b^2 = c^2 \)',
        );
        expect(inlineMaths[2].latex, 'x_i');
        expect(
          src.substring(
            inlineMaths[2].span.startOffset,
            inlineMaths[2].span.endOffset,
          ),
          r'\(x_i\)',
        );

        // Also works inside GFM pipe tables and links.
        final MarkdownDocument tableDoc = defaultEngine.parse(
          '| Expr | Link |\n| :--- | :--- |\n| \\(x^2\\) | [ref \\(y\\)](https://example.com) |\n',
        );
        final TableNode table = tableDoc.blocks.single as TableNode;
        expect(
          table.rows.single[0].children
              .whereType<MathInlineNode>()
              .single
              .latex,
          'x^2',
        );
        final LinkNode link = table.rows.single[1].children
            .whereType<LinkNode>()
            .single;
        expect(link.children.whereType<MathInlineNode>().single.latex, 'y');
      },
    );

    test(
      'keeps currency, escaped delimiters, and unbalanced \\( safe without eating text',
      () {
        const String src =
            r'Price $5 and $10, escaped \$x\$, escaped \\(y\), triple \\\(z\), empty \(\) \( \), unbalanced \(foo and *bold* and \*esc\*!';
        final MarkdownDocument doc = defaultEngine.parse(src);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        final List<MathInlineNode> maths = para.children
            .whereType<MathInlineNode>()
            .toList();
        expect(maths.length, 1);
        expect(maths.single.latex, 'z');

        expect(
          para.children.whereType<EmphasisNode>().single.toPlainText(),
          'bold',
        );
        final String plain = para.toPlainText();
        expect(plain, contains(r'$5 and $10'));
        expect(plain, contains(r'$x$'));
        expect(plain, contains(r'\(y)'));
        expect(plain, contains('() ( )'));
        expect(plain, contains('(foo and bold and *esc*!'));

        // Unbalanced `\\(` before valid `\\(valid\\)` does not swallow valid math.
        final MarkdownDocument twoOpenDoc = defaultEngine.parse(
          r'First \( literal, then \(x^2\) done.',
        );
        final ParagraphNode twoOpenPara =
            twoOpenDoc.blocks.single as ParagraphNode;
        expect(
          twoOpenPara.children.whereType<MathInlineNode>().single.latex,
          'x^2',
        );
        expect(twoOpenPara.toPlainText(), contains('First ( literal'));
      },
    );

    test(
      'parses single-line, multi-line, and flexible \$\$...\$\$ and \\[...\\] display math',
      () {
        const String src = '''
\$\$ a^2 + b^2 = c^2 \$\$

\$\$
\\int_{-\\infty}^{\\infty} e^{-x^2}\\,dx = \\sqrt{\\pi}
\$\$

\$\$ \\int_0^1 x\\,dx
= \\frac{1}{2}
\$\$

\$\$ \\sum_{i=1}^n i
= \\frac{n(n+1)}{2} \$\$

\\[ a^2 + b^2 = c^2 \\]

\\[
\\begin{aligned}
x &= 1 \\\\
y &= 2
\\end{aligned}
\\]

\\[ \\alpha +
\\beta = \\gamma \\]

> \\[
> e^{i\\pi} + 1 = 0
> \\]
''';
        final MarkdownDocument doc = defaultEngine.parse(src);
        final List<MathBlockNode> blocks = doc.blocks
            .whereType<MathBlockNode>()
            .toList();
        expect(blocks.length, 7);
        expect(blocks[0].latex, 'a^2 + b^2 = c^2');
        expect(
          blocks[1].latex,
          r'\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}',
        );
        expect(blocks[2].latex, '\\int_0^1 x\\,dx\n= \\frac{1}{2}');
        expect(blocks[3].latex, '\\sum_{i=1}^n i\n= \\frac{n(n+1)}{2}');
        expect(blocks[4].latex, 'a^2 + b^2 = c^2');
        expect(
          blocks[5].latex,
          '\\begin{aligned}\nx &= 1 \\\\\ny &= 2\n\\end{aligned}',
        );
        expect(blocks[6].latex, '\\alpha +\n\\beta = \\gamma');

        final BlockQuoteNode quote = doc.blocks
            .whereType<BlockQuoteNode>()
            .single;
        expect(
          quote.children.whereType<MathBlockNode>().single.latex,
          r'e^{i\pi} + 1 = 0',
        );
      },
    );

    test(
      'handles escaped \\\\[ / \\\\] and unbalanced \\[ / \$\$ without swallowing following blocks',
      () {
        const String src = '''
\\[unbalanced display opener

\\[not a link](https://example.com)

\\\\[not math\\]

\\[\ninside fenced check\n\n```
\\]
```

\$\$5 and \$10

Second paragraph intact.
''';
        final MarkdownDocument doc = defaultEngine.parse(src);
        expect(doc.blocks.whereType<MathBlockNode>(), isEmpty);
        expect(doc.blocks.whereType<ParagraphNode>().length, 6);
        expect(doc.blocks.whereType<CodeBlockNode>().length, 1);

        final String html = doc.toHtml();
        expect(html, contains('<p>[unbalanced display opener</p>'));
        expect(
          html,
          contains(
            '<p>[not a link](<a href="https://example.com">https://example.com</a>)</p>',
          ),
        );
        expect(html, contains('<p>\\[not math]</p>'));
        expect(html, contains('<p>Second paragraph intact.</p>'));

        // Escaped `\\]` (2 backslashes + `]`) must not close early; `\\\\\\]` (3 backslashes + `]`) does close.
        final MarkdownDocument escDoc = defaultEngine.parse(
          '\\[\nx \\\\]\n\\]\n\n\\[ y \\\\\\]',
        );
        final List<MathBlockNode> escBlocks = escDoc.blocks
            .whereType<MathBlockNode>()
            .toList();
        expect(escBlocks.length, 2);
        expect(escBlocks[0].latex, 'x \\\\]');
        expect(escBlocks[1].latex, 'y \\\\');
      },
    );

    test(
      'preserves strict CommonMark and GFM compliance when math is disabled',
      () {
        const String src = r'''Inline $E = mc^2$ and \(x^2\)

$$
a^2 + b^2 = c^2
$$

\[
c^2 = a^2 + b^2
\]
''';
        for (final MarkdownOptions opts in const <MarkdownOptions>[
          MarkdownOptions.commonMark(),
          MarkdownOptions.gfm(),
        ]) {
          final MarkdownDocument doc = defaultEngine.parse(src, options: opts);
          expect(doc.blocks.whereType<MathBlockNode>(), isEmpty);
          for (final ParagraphNode p in doc.blocks.whereType<ParagraphNode>()) {
            expect(p.children.whereType<MathInlineNode>(), isEmpty);
          }
          final String html = doc.toHtml();
          expect(html, contains(r'<p>Inline $E = mc^2$ and (x^2)</p>'));
          expect(html, contains('<p>[\nc^2 = a^2 + b^2\n]</p>'));
        }
      },
    );
  });

  group('Figure container parsing', () {
    const MarkdownEngine extEngine = MarkdownEngine(
      defaultOptions: MarkdownOptions.extended(),
    );

    test(
      'parses <figure> when <figcaption> and </figure> lack a blank line',
      () {
        const String src = '''
<figure>

```mermaid
flowchart LR
  YAML["Frontmatter"] --> Alerts["AlertNode"]
```

<figcaption>Figure 1: Structured extension nodes exposed in the **AST**.</figcaption>
</figure>
''';
        final MarkdownDocument doc = extEngine.parse(src);
        expect(doc.blocks.whereType<HtmlBlockNode>(), isEmpty);
        final FigureBlockNode figure = doc.blocks
            .whereType<FigureBlockNode>()
            .single;
        expect(figure.children.single, isA<CodeBlockNode>());
        expect(
          figure.caption,
          'Figure 1: Structured extension nodes exposed in the AST.',
        );
        expect(figure.captionInlines.whereType<StrongNode>().length, 1);
      },
    );

    test(
      'handles compact <figure>, multi-line <figcaption>, trailing HTML, and unclosed fallback',
      () {
        const String src = '''
<figure>
<figcaption>Line 1
Line 2</figcaption>
</figure>
<div class="after">Sibling HTML</div>

<figure>

![Photo](https://example.com/photo.png)

<figcaption>Caption mentioning `</figure>` literally</figcaption></figure>

<figure>

![Unclosed](https://example.com/unclosed.png)

<figcaption>Never closed
''';
        final MarkdownDocument doc = extEngine.parse(src);
        final List<FigureBlockNode> figures = doc.blocks
            .whereType<FigureBlockNode>()
            .toList();
        expect(figures.length, 2);

        expect(figures[0].children, isEmpty);
        expect(figures[0].caption, 'Line 1\nLine 2');

        expect(figures[1].children.single, isA<ParagraphNode>());
        expect(figures[1].caption, 'Caption mentioning </figure> literally');
        expect(figures[1].captionInlines.whereType<CodeSpanNode>().length, 1);

        final List<HtmlBlockNode> htmlBlocks = doc.blocks
            .whereType<HtmlBlockNode>()
            .toList();
        expect(
          htmlBlocks.any((HtmlBlockNode h) => h.html.contains('Sibling HTML')),
          isTrue,
        );
        expect(
          htmlBlocks.any((HtmlBlockNode h) => h.html.startsWith('<figure>')),
          isTrue,
        );
      },
    );
  });

  group('figure caption position', () {
    const MarkdownEngine defaultEngine = MarkdownEngine();

    FigureBlockNode onlyFigure(String source) {
      final MarkdownDocument doc = defaultEngine.parse(source);
      return doc.blocks.whereType<FigureBlockNode>().single;
    }

    test('captionPosition equals the caption\'s place in source on every '
        'extraction path', () {
      // Mutations that must turn this red:
      // - `figureCaptionIndex` returns null (every caption reads as last);
      // - the parser records `inner.length` after the caption's chunk, not
      //   when the caption slice is taken (a caption that leads its chunk
      //   reads as following the chunk's content).
      const List<
        ({String path, String source, int position, int count, int? index})
      >
      cases =
          <({String path, String source, int position, int count, int? index})>[
            (
              path: 'opening line, first',
              source:
                  '<figure><figcaption>Cap</figcaption>\n\n'
                  '![a](a.png)\n\n</figure>\n',
              position: 0,
              count: 1,
              index: 0,
            ),
            (
              path: 'own chunk, first',
              source:
                  '<figure>\n\n<figcaption>Cap</figcaption>\n\n'
                  '![a](a.png)\n\n</figure>\n',
              position: 0,
              count: 1,
              index: 0,
            ),
            (
              path: 'own chunk, between',
              source:
                  '<figure>\n\n![a](a.png)\n\n<figcaption>Cap</figcaption>\n\n'
                  '![b](b.png)\n\n</figure>\n',
              position: 1,
              count: 2,
              index: 1,
            ),
            (
              path: 'own chunk, last',
              source:
                  '<figure>\n\n![a](a.png)\n\n<figcaption>Cap</figcaption>\n\n'
                  '</figure>\n',
              position: 1,
              count: 1,
              index: null,
            ),
            (
              path: 'same chunk, first',
              source:
                  '<figure>\n\n<figcaption>Cap</figcaption>\n<p>After</p>\n\n'
                  '</figure>\n',
              position: 0,
              count: 1,
              index: 0,
            ),
            (
              path: 'same chunk, between',
              source:
                  '<figure>\n\n<p>Before</p>\n<figcaption>Cap</figcaption>\n'
                  '<p>After</p>\n\n</figure>\n',
              position: 1,
              count: 2,
              index: 1,
            ),
            (
              path: 'same chunk, last',
              source:
                  '<figure>\n\n<p>Before</p>\n<figcaption>Cap</figcaption>\n\n'
                  '</figure>\n',
              position: 1,
              count: 1,
              index: null,
            ),
            (
              path: 'one chunk with the opening and closing lines, first',
              source:
                  '<figure>\n<figcaption>Cap</figcaption>\n<p>After</p>\n'
                  '</figure>\n',
              position: 0,
              count: 1,
              index: 0,
            ),
            (
              path: 'one chunk with the opening and closing lines, between',
              source:
                  '<figure>\n<p>Before</p>\n<figcaption>Cap</figcaption>\n'
                  '<p>After</p>\n</figure>\n',
              position: 1,
              count: 2,
              index: 1,
            ),
            (
              path: 'closing line, last',
              source:
                  '<figure>\n\n![a](a.png)\n\n'
                  '<figcaption>Cap</figcaption></figure>\n',
              position: 1,
              count: 1,
              index: null,
            ),
            (
              path: 'closing line after content in its chunk, last',
              source:
                  '<figure>\n\n![a](a.png)\n\n<p>Before</p>\n'
                  '<figcaption>Cap</figcaption></figure>\n',
              position: 2,
              count: 2,
              index: null,
            ),
          ];
      for (final ({
            String path,
            String source,
            int position,
            int count,
            int? index,
          })
          c
          in cases) {
        final FigureBlockNode figure = onlyFigure(c.source);
        expect(figure.caption, 'Cap', reason: c.path);
        expect(figure.hasCaption, isTrue, reason: c.path);
        expect(figure.children, hasLength(c.count), reason: c.path);
        expect(figure.captionPosition, c.position, reason: c.path);
        expect(figure.captionIndex, c.index, reason: c.path);
      }
    });

    test('a figure without a caption reads its caption position as after '
        'the last child', () {
      final FigureBlockNode figure = onlyFigure(
        '<figure>\n\n![a](a.png)\n\n![b](b.png)\n\n</figure>\n',
      );
      expect(figure.hasCaption, isFalse);
      expect(figure.captionIndex, isNull);
      expect(figure.captionPosition, 2);
    });

    test('an empty <figcaption> is a caption: it keeps its place', () {
      // Mutation that must turn this red: `hasCaption` reads only the
      // caption inlines (an empty caption has none, so it reads as last).
      final FigureBlockNode figure = onlyFigure(
        '<figure>\n\n<figcaption></figcaption>\n\n![a](a.png)\n\n'
        '</figure>\n',
      );
      expect(figure.caption, '');
      expect(figure.captionInlines, isEmpty);
      expect(figure.hasCaption, isTrue);
      expect(figure.captionIndex, 0);
      expect(figure.captionPosition, 0);
    });

    test('two <figcaption>s: the first is the caption and the second stays '
        'at its place as an HTML block, on every extraction path', () {
      // Mutations that must turn this red:
      // - a later `<figcaption>` slice overwrites the caption (the second
      //   caption's text becomes the caption and the first's is lost);
      // - the caption slice ends at the last `</figcaption>` on its line,
      //   not the first (two captions on one line read as one caption).
      const List<({String path, String source, int position, int secondAt})>
      cases = <({String path, String source, int position, int secondAt})>[
        (
          path: 'opening line',
          source:
              '<figure><figcaption>One</figcaption>\n\n![a](a.png)\n\n'
              '<figcaption>Two</figcaption>\n\n</figure>\n',
          position: 0,
          secondAt: 1,
        ),
        (
          path: 'own chunk',
          source:
              '<figure>\n\n<figcaption>One</figcaption>\n\n![a](a.png)\n\n'
              '<figcaption>Two</figcaption>\n\n</figure>\n',
          position: 0,
          secondAt: 1,
        ),
        (
          path: 'own chunk, caption between',
          source:
              '<figure>\n\n![a](a.png)\n\n<figcaption>One</figcaption>\n\n'
              '<figcaption>Two</figcaption>\n\n</figure>\n',
          position: 1,
          secondAt: 1,
        ),
        (
          path: 'same chunk',
          source:
              '<figure>\n\n<figcaption>One</figcaption>\n<p>Mid</p>\n'
              '<figcaption>Two</figcaption>\n\n</figure>\n',
          position: 0,
          secondAt: 1,
        ),
        (
          path: 'same chunk, adjacent',
          source:
              '<figure>\n\n![a](a.png)\n\n<figcaption>One</figcaption>\n'
              '<figcaption>Two</figcaption>\n\n</figure>\n',
          position: 1,
          secondAt: 1,
        ),
        (
          path: 'one chunk with the opening and closing lines',
          source:
              '<figure>\n<figcaption>One</figcaption>\n'
              '<figcaption>Two</figcaption>\n</figure>\n',
          position: 0,
          secondAt: 0,
        ),
        (
          path: 'closing line',
          source:
              '<figure>\n\n<figcaption>One</figcaption>\n\n![a](a.png)\n\n'
              '<figcaption>Two</figcaption></figure>\n',
          position: 0,
          secondAt: 1,
        ),
        (
          path: 'opening line, both on one line',
          source:
              '<figure><figcaption>One</figcaption><figcaption>Two</figcaption>'
              '\n\n![a](a.png)\n\n</figure>\n',
          position: 0,
          secondAt: 0,
        ),
        (
          path: 'own chunk, both on one line',
          source:
              '<figure>\n\n![a](a.png)\n\n'
              '<figcaption>One</figcaption><figcaption>Two</figcaption>\n\n'
              '</figure>\n',
          position: 1,
          secondAt: 1,
        ),
        (
          path: 'own chunk, both on one line with a space between',
          source:
              '<figure>\n\n![a](a.png)\n\n'
              '<figcaption>One</figcaption> <figcaption>Two</figcaption>\n\n'
              '</figure>\n',
          position: 1,
          secondAt: 1,
        ),
        (
          path: 'same chunk, both on one line',
          source:
              '<figure>\n\n<p>Before</p>\n'
              '<figcaption>One</figcaption><figcaption>Two</figcaption>\n'
              '<p>After</p>\n\n</figure>\n',
          position: 1,
          secondAt: 1,
        ),
        (
          path:
              'one chunk with the opening and closing lines, both on one '
              'line',
          source:
              '<figure>\n<figcaption>One</figcaption><figcaption>Two'
              '</figcaption>\n</figure>\n',
          position: 0,
          secondAt: 0,
        ),
        (
          path: 'closing line, both on one line',
          source:
              '<figure>\n\n![a](a.png)\n\n'
              '<figcaption>One</figcaption><figcaption>Two</figcaption>'
              '</figure>\n',
          position: 1,
          secondAt: 1,
        ),
      ];
      for (final ({String path, String source, int position, int secondAt}) c
          in cases) {
        final FigureBlockNode figure = onlyFigure(c.source);
        expect(figure.caption, 'One', reason: c.path);
        expect(figure.captionPosition, c.position, reason: c.path);
        final MarkdownBlockNode second = figure.children[c.secondAt];
        expect(second, isA<HtmlBlockNode>(), reason: c.path);
        expect(
          (second as HtmlBlockNode).html.trim(),
          '<figcaption>Two</figcaption>',
          reason: c.path,
        );
        expect(
          c.source.substring(second.span.startOffset, second.span.endOffset),
          startsWith('<figcaption>Two</figcaption>'),
          reason:
              '${c.path}: the second caption\'s span starts at its open '
              'tag',
        );
        expect(
          figure.children.where(
            (MarkdownBlockNode b) => b.toPlainText().contains('One'),
          ),
          isEmpty,
          reason: '${c.path}: the first caption is not also a child',
        );
      }
    });
  });

  group('figure parts in source order', () {
    const MarkdownEngine defaultEngine = MarkdownEngine();
    const String imgA = '<img src="https://x.test/a.png" alt="a" />';
    const String imgB = '<img src="https://x.test/b.png" alt="b" />';
    const String imgC = '<img src="https://x.test/c.png" alt="c" />';

    const List<
      ({
        String name,
        String source,
        String html,
        String text,
        List<String> images,
      })
    >
    cases =
        <
          ({
            String name,
            String source,
            String html,
            String text,
            List<String> images,
          })
        >[
          (
            name: 'caption first',
            source:
                '<figure>\n\n'
                '<figcaption>Cap ![c](https://x.test/c.png)</figcaption>\n\n'
                '![a](https://x.test/a.png)\n\nBody\n\n</figure>\n',
            html:
                '<figure>\n<figcaption>Cap $imgC</figcaption>\n'
                '<p>$imgA</p>\n<p>Body</p>\n</figure>\n',
            text: 'Cap c\na\n\nBody',
            images: <String>['https://x.test/c.png', 'https://x.test/a.png'],
          ),
          (
            name: 'caption between',
            source:
                '<figure>\n\n![a](https://x.test/a.png)\n\n'
                '<figcaption>Cap ![c](https://x.test/c.png)</figcaption>\n\n'
                '![b](https://x.test/b.png)\n\n</figure>\n',
            html:
                '<figure>\n<p>$imgA</p>\n<figcaption>Cap $imgC</figcaption>\n'
                '<p>$imgB</p>\n</figure>\n',
            text: 'a\nCap c\nb',
            images: <String>[
              'https://x.test/a.png',
              'https://x.test/c.png',
              'https://x.test/b.png',
            ],
          ),
          (
            name: 'caption last',
            source:
                '<figure>\n\n![a](https://x.test/a.png)\n\n'
                '<figcaption>Cap ![c](https://x.test/c.png)</figcaption>\n\n'
                '</figure>\n',
            html:
                '<figure>\n<p>$imgA</p>\n<figcaption>Cap $imgC</figcaption>\n'
                '</figure>\n',
            text: 'a\nCap c',
            images: <String>['https://x.test/a.png', 'https://x.test/c.png'],
          ),
        ];

    test('toHtml, plain text, rendered text and remoteImageAddresses follow '
        'source order', () {
      // Mutations that must turn this red:
      // - the export, the plain text or the rendered text visits the children
      //   before the caption (a leading or middle caption moves last);
      // - `collectRemoteImagesInto` walks the children before the caption
      //   (the caption's image address moves last);
      // - the rendered text writes its separator only before a caption (a
      //   leading caption runs into the child after it).
      for (final c in cases) {
        final MarkdownDocument doc = defaultEngine.parse(c.source);
        final FigureBlockNode figure = doc.blocks.single as FigureBlockNode;
        expect(doc.toHtml(), c.html, reason: c.name);
        expect(figure.toPlainText(), c.text, reason: c.name);
        expect(doc.toPlainText(), c.text, reason: c.name);
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          c.text,
          reason: c.name,
        );
        expect(doc.renderedTextOf(figure).text, c.text, reason: c.name);
        expect(doc.remoteImageAddresses, c.images, reason: c.name);
      }
    });

    test('blockPathAt and the source offsets of rendered matches follow '
        'source order', () {
      // Mutation that must turn this red: the rendered-text walk visits the
      // children before the caption (the offset of `Cap` lands in a child,
      // and the child's offset in the caption).
      for (final c in cases) {
        final MarkdownDocument doc = defaultEngine.parse(c.source);
        final FigureBlockNode figure = doc.blocks.single as FigureBlockNode;
        final MarkdownRenderedText rendered = doc.renderedTextOf(figure);
        final int capAt = rendered.text.indexOf('Cap');
        expect(capAt, c.text.indexOf('Cap'), reason: c.name);
        expect(rendered.blockPathAt(capAt), <MarkdownBlockNode>[
          figure,
        ], reason: '${c.name}: the caption belongs to the figure itself');
        expect(
          rendered.inlineAt(capAt),
          same(figure.captionInlines.first),
          reason: '${c.name}: a match in the caption is the caption\'s text',
        );
        // The first child's image alt, `a`, starts the text or a line.
        final int aAt = rendered.text.startsWith('a\n')
            ? 0
            : rendered.text.indexOf('\na\n') + 1;
        final List<MarkdownBlockNode> aPath = rendered.blockPathAt(aAt);
        expect(aPath, hasLength(2), reason: c.name);
        expect(aPath.last, figure.children.first, reason: c.name);
        expect(
          rendered.inlineAt(aAt)!.span.startOffset,
          c.source.indexOf('![a]'),
          reason: '${c.name}: a match in the first child maps to its source',
        );
        expect(
          capAt < aAt,
          c.source.indexOf('Cap') < c.source.indexOf('![a]'),
          reason: '${c.name}: rendered offsets keep source order',
        );
      }
    });

    test('footnote numbers follow source order across the caption and the '
        'children', () {
      // Mutation that must turn this red: resolve the caption inlines before
      // the children (the caption's reference takes number 1 whatever its
      // place).
      final MarkdownDocument last = defaultEngine.parse(
        '<figure>\n\nBody[^a]\n\n<figcaption>Cap[^b]</figcaption>\n\n'
        '</figure>\n\n[^a]: A.\n[^b]: B.\n',
      );
      final FigureBlockNode lastFigure = last.blocks.first as FigureBlockNode;
      expect(lastFigure.toPlainText(), 'Body[1]\nCap[2]');
      expect(
        last.footnotes.map((FootnoteDefinitionNode f) => f.label),
        <String>['a', 'b'],
      );
      final MarkdownDocument first = defaultEngine.parse(
        '<figure>\n\n<figcaption>Cap[^b]</figcaption>\n\nBody[^a]\n\n'
        '</figure>\n\n[^a]: A.\n[^b]: B.\n',
      );
      final FigureBlockNode firstFigure = first.blocks.first as FigureBlockNode;
      expect(firstFigure.toPlainText(), 'Cap[1]\nBody[2]');
      expect(
        first.footnotes.map((FootnoteDefinitionNode f) => f.label),
        <String>['b', 'a'],
      );
    });

    test('an empty caption takes no separator in plain or rendered text', () {
      final MarkdownDocument doc = defaultEngine.parse(
        '<figure>\n\n![a](https://x.test/a.png)\n\n<figcaption></figcaption>'
        '\n\n![b](https://x.test/b.png)\n\n</figure>\n',
      );
      final FigureBlockNode figure = doc.blocks.single as FigureBlockNode;
      expect(figure.captionPosition, 1);
      expect(figure.toPlainText(), 'a\n\nb');
      expect(doc.renderedTextOf(figure).text, 'a\n\nb');
    });

    test('a part that writes no rendered text takes no separator beside the '
        'caption', () {
      // Mutation that must turn this red: the rendered text writes the
      // separator before every part after the first (`_emitRun(sep)` then the
      // part) in place of `_writeWithTentativeSep`, so an HTML comment beside
      // the caption leaves `Cap\n\n\nBody` and `One\n\n\nCap`.
      for (final ({String name, String source, String text}) c
          in const <({String name, String source, String text})>[
            (
              name: 'a comment after a leading caption',
              source:
                  '<figure>\n\n<figcaption>Cap</figcaption>\n\n<!-- c -->\n\n'
                  'Body\n\n</figure>\n',
              text: 'Cap\nBody',
            ),
            (
              name: 'a comment before a trailing caption',
              source:
                  '<figure>\n\nOne\n\n<!-- c -->\n\n'
                  '<figcaption>Cap</figcaption>\n\n</figure>\n',
              text: 'One\nCap',
            ),
          ]) {
        final MarkdownDocument doc = defaultEngine.parse(c.source);
        final FigureBlockNode figure = doc.blocks.single as FigureBlockNode;
        expect(figure.children, hasLength(2), reason: c.name);
        expect(
          figure.children.whereType<HtmlBlockNode>(),
          hasLength(1),
          reason: '${c.name}: the comment is a child that writes no text',
        );
        expect(doc.renderedTextOf(figure).text, c.text, reason: c.name);
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          c.text,
          reason: c.name,
        );
      }
    });
  });

  group('Abbreviations inside explicit <abbr>', () {
    List<AbbrInlineNode> collectAbbrs(List<MarkdownInlineNode> nodes) {
      final List<AbbrInlineNode> found = <AbbrInlineNode>[];
      void walk(List<MarkdownInlineNode> list) {
        for (final MarkdownInlineNode node in list) {
          switch (node) {
            case AbbrInlineNode():
              found.add(node);
              walk(node.children);
            case EmphasisNode():
              walk(node.children);
            case StrongNode():
              walk(node.children);
            case StrikethroughNode():
              walk(node.children);
            case HighlightNode():
              walk(node.children);
            case SubscriptNode():
              walk(node.children);
            case SuperscriptNode():
              walk(node.children);
            case LinkNode():
              walk(node.children);
            case AnchorInlineNode():
              walk(node.children);
            case KbdInlineNode():
              walk(node.children);
            case TextNode() ||
                SoftBreakNode() ||
                HardBreakNode() ||
                InlineBreakNode() ||
                CodeSpanNode() ||
                ImageNode() ||
                PictureInlineNode() ||
                MathInlineNode() ||
                FootnoteRefNode() ||
                RawHtmlInlineNode():
              break;
          }
        }
      }

      walk(nodes);
      return found;
    }

    final List<({String name, MarkdownOptions options, bool keepsRawAbbr})>
    configs = <({String name, MarkdownOptions options, bool keepsRawAbbr})>[
      (name: 'default', options: const MarkdownOptions(), keepsRawAbbr: true),
      (
        name: 'github + engine tag set',
        options: MarkdownOptions.github().copyWith(
          abbreviations: true,
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
        keepsRawAbbr: true,
      ),
      (
        name: 'github',
        options: MarkdownOptions.github().copyWith(abbreviations: true),
        keepsRawAbbr: false,
      ),
    ];

    test('explicit <abbr> suppresses abbreviation definitions while later '
        'occurrences still expand', () {
      const String source =
          '*[HTML]: HyperText Markup Language\n\n'
          '<abbr title="own">HTML</abbr> and HTML\n';
      for (final ({String name, MarkdownOptions options, bool keepsRawAbbr}) c
          in configs) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: c.options,
        );
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        final List<AbbrInlineNode> abbrs = collectAbbrs(para.children);
        expect(abbrs, hasLength(1), reason: c.name);
        expect(abbrs.single.title, 'HyperText Markup Language', reason: c.name);
        expect(
          (abbrs.single.children.single as TextNode).text,
          'HTML',
          reason: c.name,
        );
        final String html = doc.toHtml();
        expect(
          html,
          c.keepsRawAbbr
              ? '<p><abbr title="own">HTML</abbr> and '
                    '<abbr title="HyperText Markup Language">HTML</abbr></p>\n'
              : '<p>HTML and '
                    '<abbr title="HyperText Markup Language">HTML</abbr></p>\n',
          reason: c.name,
        );
      }
    });

    test(
      'explicit <abbr> suppresses abbreviation expansion inside nested emphasis',
      () {
        const String source =
            '*[HTML]: HyperText Markup Language\n\n'
            '<abbr>*HTML*</abbr>\n';
        for (final ({String name, MarkdownOptions options, bool keepsRawAbbr}) c
            in configs) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: c.options,
          );
          final ParagraphNode para = doc.blocks.single as ParagraphNode;
          expect(collectAbbrs(para.children), isEmpty, reason: c.name);
        }
      },
    );

    test(
      'headings and Markdown links outside <abbr> still wrap abbreviations',
      () {
        const String source =
            '*[HTML]: HyperText Markup Language\n\n'
            '# Heading with HTML\n\n'
            '[HTML link](https://example.com)\n';
        for (final ({String name, MarkdownOptions options, bool keepsRawAbbr}) c
            in configs) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: c.options,
          );
          final HeadingNode heading = doc.blocks[0] as HeadingNode;
          final ParagraphNode para = doc.blocks[1] as ParagraphNode;
          final List<AbbrInlineNode> headingAbbrs = collectAbbrs(
            heading.children,
          );
          final List<AbbrInlineNode> linkAbbrs = collectAbbrs(para.children);
          expect(headingAbbrs, hasLength(1), reason: c.name);
          expect(
            headingAbbrs.single.title,
            'HyperText Markup Language',
            reason: c.name,
          );
          expect(linkAbbrs, hasLength(1), reason: c.name);
          expect(
            linkAbbrs.single.title,
            'HyperText Markup Language',
            reason: c.name,
          );
        }
      },
    );
  });
}
