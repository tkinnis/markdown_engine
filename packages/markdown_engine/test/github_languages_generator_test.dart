// The generator of the fence languages GitHub highlights: reading Linguist's
// `languages.yml`, building the three key sets, rendering the generated
// library, the `--check` comparison and the pins REFERENCE.md records.
//
// Each test names the mutation that fails it.

import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/generate_github_languages.dart'
    show
        linguistCommit,
        linguistLanguagesSha256,
        linguistLicenseSha256,
        linguistRepo,
        linguistTag;
import '../../../tool/src/linguist_languages.dart';
import '../../../tool/src/sha256.dart';
import 'support/repo_root.dart';

/// A `languages.yml` excerpt in Linguist's shape: a highlighted language
/// with aliases, a two-word name, a `tm_scope: none` language that shares
/// an extension with a highlighted one, quoted and unquoted keys, items and
/// scalars, an upper-case alias and extension of a highlighted language, and
/// fields the reader skips.
const String _excerpt = '''
# Defines all languages known to GitHub.
#
# Required fields:
#    tm_scope - The TextMate scope.
---
Adblock Filter List:
  type: data
  color: "#800000"
  extensions:
  - ".txt"
  - ".TXT2"
  aliases:
  - ad block
  - adblock
  tm_scope: text.adblock
  ace_mode: text
  language_id: 884614762
Dart:
  type: programming
  color: "#00B4AB"
  extensions:
  - ".dart"
  interpreters:
  - dart
  aliases:
  - "DartLang"
  tm_scope: source.dart
  ace_mode: dart
  codemirror_mode: dart
  codemirror_mime_type: application/dart
  language_id: 87
"Git Config":
  type: data
  extensions:
  - ".gitconfig"
  filenames:
  - ".gitmodules"
  - gitconfig
  aliases:
  - gitconfig
  - gitmodules

  tm_scope: "source.gitconfig"
  language_id: 807968997
Text:
  type: prose
  wrap: true
  aliases:
  - fundamental
  - plain text
  extensions:
  - ".txt"
  - ".FR"
  filenames:
  - COPYING
  tm_scope: none
  ace_mode: text
  language_id: 372
'Unix Assembly':
  type: programming
  extensions:
  - ".s"
  aliases:
  - 'odin''s asm'
  tm_scope: "none"
  language_id: 120
''';

/// The excerpt's sets, read once.
GithubLanguageSets _sets() =>
    githubLanguageSetsOf(parseLinguistLanguages(_excerpt));

LinguistProvenance _provenance(GithubLanguageSets sets) => LinguistProvenance(
  repo: linguistRepo,
  tag: linguistTag,
  commit: linguistCommit,
  languagesSha256: linguistLanguagesSha256,
  licenseSha256: linguistLicenseSha256,
  licenseText:
      'Copyright (c) 2017 GitHub, Inc.\n\nPermission is hereby granted',
  highlightedAliasCount: sets.highlightedAliases.length,
  plainAliasCount: sets.plainAliases.length,
  highlightedExtensionCount: sets.highlightedExtensions.length,
  keyBytes: githubLanguageKeyBytes(sets),
  tableSha256: sha256Utf8(githubLanguagesCanonicalText(sets)),
);

/// The message of the [FormatException] [parseLinguistLanguages] throws
/// on [yaml].
String _formatError(String yaml) {
  try {
    parseLinguistLanguages(yaml);
  } on FormatException catch (error) {
    return error.message;
  }
  fail('no FormatException for:\n$yaml');
}

void main() {
  group('parseLinguistLanguages', () {
    // Mutation: skip a field's sequence instead of reading it (Dart's
    // aliases or Text's extensions go missing).
    test('reads names, scopes, aliases and extensions, quoted or not, and '
        'skips every other field', () {
      final List<LinguistLanguage> languages = parseLinguistLanguages(_excerpt);
      expect(
        <String>[for (final LinguistLanguage l in languages) l.name],
        <String>[
          'Adblock Filter List',
          'Dart',
          'Git Config',
          'Text',
          'Unix Assembly',
        ],
      );
      final LinguistLanguage dart = languages[1];
      expect(dart.tmScope, 'source.dart');
      expect(dart.aliases, <String>['DartLang']);
      expect(dart.extensions, <String>['.dart']);
      final LinguistLanguage gitConfig = languages[2];
      expect(gitConfig.tmScope, 'source.gitconfig');
      expect(gitConfig.aliases, <String>['gitconfig', 'gitmodules']);
      expect(gitConfig.extensions, <String>['.gitconfig']);
      final LinguistLanguage text = languages[3];
      expect(text.tmScope, 'none');
      expect(text.aliases, <String>['fundamental', 'plain text']);
      expect(text.extensions, <String>['.txt', '.FR']);
      expect(languages[4].tmScope, 'none');
      expect(languages[4].aliases, <String>["odin's asm"]);
    });

    // Mutation: skip unknown lines inside aliases instead of throwing.
    test('an unknown shape inside aliases throws with its line number', () {
      const String head = 'Dart:\n  aliases:\n';
      const String tail = '  tm_scope: source.dart\n';
      expect(_formatError('$head    - nested\n$tail'), contains('line 3'));
      expect(_formatError('$head  - key: value\n$tail'), contains('line 3'));
      expect(_formatError('$head  - "unclosed\n$tail'), contains('line 3'));
      expect(_formatError('$head  - [flow]\n$tail'), contains('line 3'));
      expect(
        _formatError('Dart:\n  tm_scope: source.dart\n  aliases: [a, b]\n'),
        contains('line 3'),
      );
    });

    // Mutations: an item after tm_scope, a repeated tm_scope, aliases or
    // extensions field, or a backslash in a double-quoted scalar read
    // instead of throwing.
    test('an item after tm_scope, a repeated field and an escape in a '
        'double-quoted scalar throw with their line numbers', () {
      expect(
        _formatError('Dart:\n  tm_scope: source.dart\n  - dartlang\n'),
        contains('line 3'),
      );
      for (final String field in <String>['aliases', 'extensions']) {
        expect(
          _formatError(
            'Dart:\n  $field:\n  tm_scope: source.dart\n  $field:\n',
          ),
          contains('line 4'),
          reason: field,
        );
      }
      expect(
        _formatError('Dart:\n  tm_scope: source.dart\n  tm_scope: none\n'),
        contains('line 3'),
      );
      expect(
        _formatError(
          'Dart:\n  aliases:\n  - "a\\\\b"\n  tm_scope: source.dart\n',
        ),
        contains('line 3'),
      );
    });

    // Mutation: accept an extension item without its leading dot, or a
    // language with no tm_scope.
    test('an extension without a dot and a language without a scope throw', () {
      expect(
        _formatError(
          'Dart:\n  extensions:\n  - dart\n  tm_scope: source.dart\n',
        ),
        contains('line 3'),
      );
      expect(
        _formatError(
          'Dart:\n  aliases:\n  - dartlang\nText:\n  tm_scope: none\n',
        ),
        contains('line 1'),
      );
    });
  });

  group('githubLanguageSetsOf', () {
    // Mutations: drop the tm_scope filter (the none languages' keys land in
    // highlightedAliases); drop the implicit alias (git-config and
    // adblock-filter-list go missing); keep an alias as written instead of
    // lower-casing it (DartLang lands in place of dartlang).
    test('the alias sets hold exactly the expected keys, lower-cased, the '
        'implicit alias included', () {
      final GithubLanguageSets sets = _sets();
      expect(sets.highlightedAliases, <String>{
        'ad block',
        'adblock',
        'adblock filter list',
        'adblock-filter-list',
        'dart',
        'dartlang',
        'git config',
        'git-config',
        'gitconfig',
        'gitmodules',
      });
      expect(sets.plainAliases, <String>{
        'fundamental',
        'odin\'s asm',
        'plain text',
        'text',
        'unix assembly',
        'unix-assembly',
      });
    });

    // Mutations: take extensions from every language (fr and s land in the
    // set); keep an extension as written instead of lower-casing it (TXT2
    // lands in place of txt2).
    test('an extension counts, lower-cased, when a highlighted language '
        'claims it', () {
      expect(_sets().highlightedExtensions, <String>{
        'dart',
        'gitconfig',
        'txt',
        'txt2',
      });
    });
  });

  group('githubLanguagesCanonicalText', () {
    // Mutation: write each set's keys in set order instead of sorted (the
    // table hash then follows the reader's order).
    test('is one line per key, the sets in fixed order, each sorted', () {
      expect(
        githubLanguagesCanonicalText(_sets()),
        'highlightedAliases ad block\n'
        'highlightedAliases adblock\n'
        'highlightedAliases adblock filter list\n'
        'highlightedAliases adblock-filter-list\n'
        'highlightedAliases dart\n'
        'highlightedAliases dartlang\n'
        'highlightedAliases git config\n'
        'highlightedAliases git-config\n'
        'highlightedAliases gitconfig\n'
        'highlightedAliases gitmodules\n'
        'plainAliases fundamental\n'
        "plainAliases odin's asm\n"
        'plainAliases plain text\n'
        'plainAliases text\n'
        'plainAliases unix assembly\n'
        'plainAliases unix-assembly\n'
        'highlightedExtensions dart\n'
        'highlightedExtensions gitconfig\n'
        'highlightedExtensions txt\n'
        'highlightedExtensions txt2\n',
      );
    });
  });

  group('renderGithubLanguagesDart', () {
    // Mutation: render the header from fixed values instead of the
    // provenance passed in.
    test('is deterministic and its header holds the pins and the table '
        'hash', () {
      final GithubLanguageSets sets = _sets();
      final LinguistProvenance provenance = _provenance(sets);
      final String a = renderGithubLanguagesDart(sets, provenance);
      expect(renderGithubLanguagesDart(_sets(), _provenance(_sets())), a);
      expect(
        a,
        startsWith(
          '// GENERATED by tool/generate_github_languages.dart; do not '
          'edit.\n',
        ),
      );
      for (final String line in <String>[
        '// Source: https://github.com/$linguistRepo\n',
        '// Tag: $linguistTag\n',
        '// Commit: $linguistCommit\n',
        '// lib/linguist/languages.yml SHA-256: $linguistLanguagesSha256\n',
        '// LICENSE SHA-256: $linguistLicenseSha256\n',
        '// Highlighted aliases: 10\n',
        '// Plain aliases: 6\n',
        '// Highlighted extensions: 4\n',
        '// Key bytes: ${githubLanguageKeyBytes(sets)}\n',
        '// Table SHA-256: '
            '${sha256Utf8(githubLanguagesCanonicalText(sets))}\n',
        '// Copyright (c) 2017 GitHub, Inc.\n',
        "import 'ast.dart' show CodeBlockNode;\n",
        'bool githubHighlightsFence(CodeBlockNode node) {\n',
      ]) {
        expect(a, contains(line));
      }
    });

    // Mutations: write the keys in set order instead of sorted, or leave a
    // quote, a backslash or a dollar sign in a key unescaped.
    test('writes each set sorted, with quotes, backslashes and dollar signs '
        'escaped', () {
      final String escaped = renderGithubLanguagesDart(
        const GithubLanguageSets(
          highlightedAliases: <String>{r'a\b', r'c$d'},
          plainAliases: <String>{},
          highlightedExtensions: <String>{},
        ),
        _provenance(_sets()),
      );
      expect(
        escaped,
        contains(
          'const Set<String> _highlightedAliases = <String>{\n'
          "  'a\\\\b',\n"
          "  'c\\\$d',\n"
          '};\n',
        ),
      );
      final String rendered = renderGithubLanguagesDart(
        _sets(),
        _provenance(_sets()),
      );
      expect(
        rendered,
        contains(
          'const Set<String> _plainAliases = <String>{\n'
          "  'fundamental',\n"
          "  'odin\\'s asm',\n"
          "  'plain text',\n"
          "  'text',\n"
          "  'unix assembly',\n"
          "  'unix-assembly',\n"
          '};\n',
        ),
      );
      expect(
        rendered,
        contains(
          'const Set<String> _highlightedExtensions = <String>{\n'
          "  'dart',\n"
          "  'gitconfig',\n"
          "  'txt',\n"
          "  'txt2',\n"
          '};\n',
        ),
      );
    });
  });

  group('generatedFileMatches', () {
    // Mutation: skip the comparison (`--check` always passes).
    test('is false when one key differs and true for equal text', () {
      final GithubLanguageSets sets = _sets();
      final String committed = renderGithubLanguagesDart(
        sets,
        _provenance(sets),
      );
      final GithubLanguageSets edited = GithubLanguageSets(
        highlightedAliases: <String>{
          ...sets.highlightedAliases.where((String key) => key != 'dartlang'),
          'dartlanguage',
        },
        plainAliases: sets.plainAliases,
        highlightedExtensions: sets.highlightedExtensions,
      );
      // The provenance is the committed one, so only one key differs.
      final String regenerated = renderGithubLanguagesDart(
        edited,
        _provenance(sets),
      );
      expect(generatedFileMatches(committed, regenerated), isFalse);
      expect(
        generatedFileMatches(
          committed,
          renderGithubLanguagesDart(_sets(), _provenance(_sets())),
        ),
        isTrue,
      );
    });
  });

  group('pins', () {
    String referenceSection() {
      final String reference = File(
        repoPath('REFERENCE.md'),
      ).readAsStringSync();
      final int start = reference.indexOf(
        '## GitHub Highlighted Fence Languages',
      );
      expect(start, isNonNegative);
      final int next = reference.indexOf('\n## ', start + 1);
      return reference.substring(start, next < 0 ? reference.length : next);
    }

    // Mutation: drop the LICENSE digest from REFERENCE.md.
    test('REFERENCE.md records the Linguist pins', () {
      final String section = referenceSection();
      for (final String pin in <String>[
        linguistRepo,
        linguistTag,
        linguistCommit,
        linguistLanguagesSha256,
        linguistLicenseSha256,
        'dart run tool/generate_github_languages.dart --check',
      ]) {
        expect(section, contains(pin), reason: pin);
      }
    });

    // Mutation: edit a count or the table digest in REFERENCE.md, or
    // regenerate the sets from other inputs.
    test('the committed sets name the pinned inputs and REFERENCE.md '
        'records their counts and digest', () {
      final String generated = File(
        packagePath('lib/src/github_languages.dart'),
      ).readAsStringSync();
      expect(generated, contains('// Tag: $linguistTag\n'));
      expect(generated, contains('// Commit: $linguistCommit\n'));
      expect(
        generated,
        contains(
          '// lib/linguist/languages.yml SHA-256: $linguistLanguagesSha256\n',
        ),
      );
      expect(
        generated,
        contains('// LICENSE SHA-256: $linguistLicenseSha256\n'),
      );
      final String section = referenceSection();
      for (final String field in <String>[
        'Highlighted aliases',
        'Plain aliases',
        'Highlighted extensions',
        'Key bytes',
        'Table SHA-256',
      ]) {
        final RegExpMatch? match = RegExp(
          '^// $field: (\\S+)\$',
          multiLine: true,
        ).firstMatch(generated);
        expect(match, isNotNull, reason: field);
        expect(section, contains('`${match!.group(1)}`'), reason: field);
      }
    });

    // Mutation: delete either digest check in the generator's main.
    test('the generator refuses inputs whose digests differ from the pins '
        'and writes nothing', () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'github_languages_generator_pins_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final File languages = File('${temp.path}/languages.yml')
        ..writeAsStringSync(_excerpt);
      final File license = File('${temp.path}/LICENSE')
        ..writeAsStringSync('Copyright (c) 2017 GitHub, Inc.\n');
      final File out = File('${temp.path}/github_languages.dart');
      final ProcessResult result =
          Process.runSync(Platform.resolvedExecutable, <String>[
            'run',
            'tool/generate_github_languages.dart',
            '--languages=${languages.path}',
            '--license=${license.path}',
            '--out=${out.path}',
          ], workingDirectory: repoRoot);
      expect(result.exitCode, 1, reason: '${result.stderr}');
      final String stderrText = '${result.stderr}';
      expect(
        stderrText,
        contains(
          'lib/linguist/languages.yml SHA-256 '
          '${sha256Utf8(_excerpt)} != pinned $linguistLanguagesSha256',
        ),
      );
      expect(
        stderrText,
        contains(
          'LICENSE SHA-256 ${sha256Utf8(license.readAsStringSync())} '
          '!= pinned $linguistLicenseSha256',
        ),
      );
      expect(out.existsSync(), isFalse);
    });
  });
}
