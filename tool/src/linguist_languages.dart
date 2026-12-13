import 'dart:convert';

export 'generated_file.dart' show generatedFileMatches;

/// One language of Linguist's `languages.yml`, with the fields the fence
/// sets read.
final class LinguistLanguage {
  /// Creates a language record.
  const LinguistLanguage({
    required this.name,
    required this.tmScope,
    required this.aliases,
    required this.extensions,
  });

  /// The language's name, its top-level key.
  final String name;

  /// The TextMate scope of its grammar, or `none` when it has none.
  final String tmScope;

  /// Its `aliases` items, as written.
  final List<String> aliases;

  /// Its `extensions` items, as written, each with its leading dot.
  final List<String> extensions;
}

/// The three key sets of the generated library, each lower-cased.
final class GithubLanguageSets {
  /// Creates the sets.
  const GithubLanguageSets({
    required this.highlightedAliases,
    required this.plainAliases,
    required this.highlightedExtensions,
  });

  /// The names, aliases and implicit aliases of the languages whose
  /// `tm_scope` is not `none`.
  final Set<String> highlightedAliases;

  /// The names, aliases and implicit aliases of the languages whose
  /// `tm_scope` is `none`.
  final Set<String> plainAliases;

  /// Every extension, without its dot, that at least one language whose
  /// `tm_scope` is not `none` claims.
  final Set<String> highlightedExtensions;
}

/// Where a generated fence language library came from.
final class LinguistProvenance {
  /// Creates provenance for a generated library.
  const LinguistProvenance({
    required this.repo,
    required this.tag,
    required this.commit,
    required this.languagesSha256,
    required this.licenseSha256,
    required this.licenseText,
    required this.highlightedAliasCount,
    required this.plainAliasCount,
    required this.highlightedExtensionCount,
    required this.keyBytes,
    required this.tableSha256,
  });

  /// Upstream repository, as `owner/name`.
  final String repo;

  /// Upstream release tag.
  final String tag;

  /// Upstream commit the tag points at.
  final String commit;

  /// SHA-256 of `lib/linguist/languages.yml` at [commit].
  final String languagesSha256;

  /// SHA-256 of `LICENSE` at [commit].
  final String licenseSha256;

  /// Full text of the upstream licence.
  final String licenseText;

  /// Number of keys in [GithubLanguageSets.highlightedAliases].
  final int highlightedAliasCount;

  /// Number of keys in [GithubLanguageSets.plainAliases].
  final int plainAliasCount;

  /// Number of keys in [GithubLanguageSets.highlightedExtensions].
  final int highlightedExtensionCount;

  /// The UTF-8 size of every key of the three sets, as
  /// [githubLanguageKeyBytes] counts it.
  final int keyBytes;

  /// SHA-256 of [githubLanguagesCanonicalText] for the sets.
  final String tableSha256;
}

/// The three fields of a language that the sets read.
const String _tmScopeField = 'tm_scope';
const String _aliasesField = 'aliases';
const String _extensionsField = 'extensions';

/// A field line two spaces in: `  name:` and what follows the colon.
final RegExp _fieldLine = RegExp(r'^  ([A-Za-z_][A-Za-z0-9_]*):(.*)$');

/// The characters that open a YAML construct other than a plain scalar.
const String _plainScalarIndicators = '-?:,[]{}#&*!|>\'"%@`';

FormatException _shapeError(int lineNumber, String message, String line) =>
    FormatException('languages.yml line $lineNumber: $message', line);

/// Reads one scalar: double-quoted with no escape, single-quoted with `''`
/// for a quote, or plain. Any other shape throws.
String _scalar(String text, int lineNumber, String line) {
  if (text.startsWith('"')) {
    final String inner = text.length >= 2 && text.endsWith('"')
        ? text.substring(1, text.length - 1)
        : '"';
    if (inner.contains('"') || inner.contains(r'\')) {
      throw _shapeError(lineNumber, 'unknown double-quoted scalar', line);
    }
    return inner;
  }
  if (text.startsWith("'")) {
    final String inner = text.length >= 2 && text.endsWith("'")
        ? text.substring(1, text.length - 1)
        : "'";
    if (inner.replaceAll("''", '').contains("'")) {
      throw _shapeError(lineNumber, 'unknown single-quoted scalar', line);
    }
    return inner.replaceAll("''", "'");
  }
  if (text.isEmpty ||
      _plainScalarIndicators.contains(text[0]) ||
      text.contains(': ') ||
      text.contains(' #') ||
      text.endsWith(':') ||
      text.contains('\t')) {
    throw _shapeError(lineNumber, 'unknown scalar "$text"', line);
  }
  return text;
}

/// Reads a key that the sets hold: printable ASCII only, since the lookup
/// lower-cases ASCII.
String _key(String text, int lineNumber, String line) {
  final String value = _scalar(text, lineNumber, line);
  for (final int unit in value.codeUnits) {
    if (unit < 0x20 || unit > 0x7E) {
      throw _shapeError(lineNumber, 'a key outside printable ASCII', line);
    }
  }
  return value;
}

/// One language as the reader collects it.
final class _LanguageBuilder {
  _LanguageBuilder(this.name, this.lineNumber);

  final String name;
  final int lineNumber;
  final Set<String> fields = <String>{};
  String? tmScope;
  final List<String> aliases = <String>[];
  final List<String> extensions = <String>[];

  LinguistLanguage build() {
    final String? scope = tmScope;
    if (scope == null) {
      throw FormatException(
        'languages.yml line $lineNumber: $name has no tm_scope',
      );
    }
    return LinguistLanguage(
      name: name,
      tmScope: scope,
      aliases: List<String>.unmodifiable(aliases),
      extensions: List<String>.unmodifiable(extensions),
    );
  }
}

/// Reads Linguist's `languages.yml` into its languages, in file order.
///
/// It reads the file's regular shape, not YAML at large: a `---` before the
/// first language; each language's name as a top-level key (`Name:` at
/// column 0, quoted or not); and, two spaces in, the three fields the sets
/// read: `tm_scope:` with a scalar, and `aliases:` and `extensions:` each
/// with a block sequence of `  - item` lines, items quoted or not. Every
/// other field and its items, comments and blank lines are skipped. A shape
/// it does not know inside those three fields, a language without a
/// `tm_scope`, a repeated field or language, an extension without its
/// leading dot, a key outside printable ASCII, or a line that is neither a
/// language nor a field throws a [FormatException] naming the line, so a
/// format change upstream stops the generator rather than producing a wrong
/// set.
List<LinguistLanguage> parseLinguistLanguages(String yaml) {
  final List<LinguistLanguage> languages = <LinguistLanguage>[];
  final Set<String> names = <String>{};
  _LanguageBuilder? current;
  // The sequence field the `  - item` lines belong to: aliases, extensions,
  // a skipped field (null) or tm_scope, which takes no items.
  String? field;
  final List<String> lines = const LineSplitter().convert(yaml);
  for (int index = 0; index < lines.length; index++) {
    final int lineNumber = index + 1;
    final String line = lines[index];
    final String trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      continue;
    }
    if (!line.startsWith(' ')) {
      if (line == '---' && current == null && languages.isEmpty) {
        continue;
      }
      if (!line.endsWith(':') || line.startsWith('\t')) {
        throw _shapeError(lineNumber, 'expected a language name', line);
      }
      final String name = _key(
        line.substring(0, line.length - 1),
        lineNumber,
        line,
      );
      if (!names.add(name)) {
        throw _shapeError(lineNumber, 'language $name repeated', line);
      }
      if (current != null) {
        languages.add(current.build());
      }
      current = _LanguageBuilder(name, lineNumber);
      field = null;
      continue;
    }
    if (current == null) {
      throw _shapeError(lineNumber, 'a field before any language', line);
    }
    if (line.startsWith('  - ')) {
      final String item = line.substring(4).trim();
      switch (field) {
        case _aliasesField:
          current.aliases.add(_key(item, lineNumber, line));
        case _extensionsField:
          final String extension = _key(item, lineNumber, line);
          if (!extension.startsWith('.') || extension.length == 1) {
            throw _shapeError(lineNumber, 'an extension without a dot', line);
          }
          current.extensions.add(extension);
        case _tmScopeField:
          throw _shapeError(lineNumber, 'an item after tm_scope', line);
      }
      continue;
    }
    final RegExpMatch? match = _fieldLine.firstMatch(line);
    if (match == null) {
      if (field == null) {
        // A deeper line of a skipped field.
        if (line.startsWith('   ')) {
          continue;
        }
      }
      throw _shapeError(lineNumber, 'unknown shape', line);
    }
    final String name = match.group(1)!;
    final String rest = match.group(2)!.trim();
    switch (name) {
      case _tmScopeField || _aliasesField || _extensionsField:
        if (!current.fields.add(name)) {
          throw _shapeError(lineNumber, '$name repeated', line);
        }
        if (name == _tmScopeField) {
          current.tmScope = _scalar(rest, lineNumber, line);
        } else if (rest.isNotEmpty) {
          throw _shapeError(lineNumber, '$name is not a block sequence', line);
        }
        field = name;
      default:
        field = null;
    }
  }
  if (current != null) {
    languages.add(current.build());
  }
  return languages;
}

/// The value of `tm_scope` for a language with no grammar.
const String _noScope = 'none';

/// The keys of [language]: its name, its aliases and Linguist's implicit
/// alias (the name with each space as `-`), all lower-cased.
Iterable<String> _aliasKeysOf(LinguistLanguage language) sync* {
  final String name = language.name.toLowerCase();
  yield name;
  yield name.replaceAll(' ', '-');
  for (final String alias in language.aliases) {
    yield alias.toLowerCase();
  }
}

/// The three key sets of [languages], lower-cased.
///
/// The reader admits printable ASCII keys only, so lower-casing here and
/// the generated lookup's ASCII lower-casing agree.
GithubLanguageSets githubLanguageSetsOf(List<LinguistLanguage> languages) {
  final Set<String> highlightedAliases = <String>{};
  final Set<String> plainAliases = <String>{};
  final Set<String> highlightedExtensions = <String>{};
  for (final LinguistLanguage language in languages) {
    if (language.tmScope == _noScope) {
      plainAliases.addAll(_aliasKeysOf(language));
      continue;
    }
    highlightedAliases.addAll(_aliasKeysOf(language));
    for (final String extension in language.extensions) {
      highlightedExtensions.add(extension.substring(1).toLowerCase());
    }
  }
  return GithubLanguageSets(
    highlightedAliases: highlightedAliases,
    plainAliases: plainAliases,
    highlightedExtensions: highlightedExtensions,
  );
}

/// The sets in their fixed order, each with the name the canonical text
/// and the generated library give it.
List<(String, Set<String>)> _namedSets(GithubLanguageSets sets) =>
    <(String, Set<String>)>[
      ('highlightedAliases', sets.highlightedAliases),
      ('plainAliases', sets.plainAliases),
      ('highlightedExtensions', sets.highlightedExtensions),
    ];

List<String> _sorted(Set<String> keys) => keys.toList()..sort();

/// The UTF-8 size of every key of the three sets, a key held by two sets
/// counted in each.
int githubLanguageKeyBytes(GithubLanguageSets sets) {
  int bytes = 0;
  for (final (String _, Set<String> keys) in _namedSets(sets)) {
    for (final String key in keys) {
      bytes += utf8.encode(key).length;
    }
  }
  return bytes;
}

/// One `<set> <key>` line per key, the sets in the order
/// `highlightedAliases`, `plainAliases`, `highlightedExtensions` and each
/// set's keys sorted, each line ending in `\n`. Its SHA-256 is the table
/// hash.
String githubLanguagesCanonicalText(GithubLanguageSets sets) {
  final StringBuffer out = StringBuffer();
  for (final (String name, Set<String> keys) in _namedSets(sets)) {
    for (final String key in _sorted(keys)) {
      out
        ..write(name)
        ..write(' ')
        ..write(key)
        ..write('\n');
    }
  }
  return out.toString();
}

/// [key] as a single-quoted Dart string literal.
String _dartString(String key) {
  final String escaped = key
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$');
  return "'$escaped'";
}

/// The dartdoc of each generated set, by name.
const Map<String, String> _setDocs = <String, String>{
  'highlightedAliases':
      '/// The names, aliases and implicit aliases (the name with each space\n'
      '/// as `-`), lower-cased, of every Linguist language whose `tm_scope`\n'
      '/// is not `none`.\n',
  'plainAliases':
      '/// The names, aliases and implicit aliases, lower-cased, of every\n'
      '/// Linguist language whose `tm_scope` is `none`.\n',
  'highlightedExtensions':
      '/// Every extension, without its dot and lower-cased, that at least one\n'
      '/// Linguist language whose `tm_scope` is not `none` claims.\n',
};

/// The lookup of the generated library, after its data.
const String _lookupSource = r"""
/// Whether GitHub highlights [node] as source code, as Linguist's
/// `languages.yml` decides.
///
/// Only a fenced block is highlighted. Its key is [CodeBlockNode.language]
/// up to the first `,`, with ASCII letters lower-cased; a null or empty
/// language is not highlighted. A key that names a language decides first,
/// as Linguist's lookup does: a language with a grammar is highlighted and
/// one whose `tm_scope` is `none` is not. A key that names no language is
/// highlighted when a language with a grammar claims it as an extension.
bool githubHighlightsFence(CodeBlockNode node) {
  final String? language = node.language;
  if (!node.isFenced || language == null || language.isEmpty) {
    return false;
  }
  final String key = _fenceLanguageKey(language);
  if (_highlightedAliases.contains(key)) {
    return true;
  }
  if (_plainAliases.contains(key)) {
    return false;
  }
  return _highlightedExtensions.contains(key);
}

/// [language] up to its first `,`, with ASCII letters lower-cased.
String _fenceLanguageKey(String language) {
  final int comma = language.indexOf(',');
  final int end = comma < 0 ? language.length : comma;
  final StringBuffer key = StringBuffer();
  for (int i = 0; i < end; i++) {
    final int unit = language.codeUnitAt(i);
    key.writeCharCode(unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit);
  }
  return key.toString();
}
""";

/// Renders the Dart source of the generated library: the header with its
/// provenance and the licence notice, the three sets, each sorted, and the
/// lookup. The output is deterministic for the same sets and provenance.
String renderGithubLanguagesDart(
  GithubLanguageSets sets,
  LinguistProvenance p,
) {
  final StringBuffer out = StringBuffer()
    ..writeln(
      '// GENERATED by tool/generate_github_languages.dart; do not edit.',
    )
    ..writeln('//')
    ..writeln('// Source: https://github.com/${p.repo}')
    ..writeln('// Tag: ${p.tag}')
    ..writeln('// Commit: ${p.commit}')
    ..writeln('// lib/linguist/languages.yml SHA-256: ${p.languagesSha256}')
    ..writeln('// LICENSE SHA-256: ${p.licenseSha256}')
    ..writeln('// Highlighted aliases: ${p.highlightedAliasCount}')
    ..writeln('// Plain aliases: ${p.plainAliasCount}')
    ..writeln('// Highlighted extensions: ${p.highlightedExtensionCount}')
    ..writeln('// Key bytes: ${p.keyBytes}')
    ..writeln('// Table SHA-256: ${p.tableSha256}')
    ..writeln('//')
    ..writeln('// Licence of the source data (MIT):')
    ..writeln('//');
  for (final String line in const LineSplitter().convert(p.licenseText)) {
    out.writeln(line.isEmpty ? '//' : '// $line');
  }
  out
    ..writeln()
    ..writeln("import 'ast.dart' show CodeBlockNode;")
    ..writeln();
  for (final (String name, Set<String> keys) in _namedSets(sets)) {
    out
      ..write(_setDocs[name])
      ..writeln('const Set<String> _$name = <String>{');
    for (final String key in _sorted(keys)) {
      out.writeln('  ${_dartString(key)},');
    }
    out
      ..writeln('};')
      ..writeln();
  }
  out.write(_lookupSource);
  return out.toString();
}
