import 'dart:io';

/// Parameter arity and named-parameter contract for a public constructor,
/// method, or top-level function.
final class CallableApi {
  /// Creates a [CallableApi] descriptor.
  const CallableApi({
    required this.minPos,
    required this.maxPos,
    required this.named,
    this.isStatic = false,
  });

  /// Parses a [CallableApi] from decoded JSON.
  factory CallableApi.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rawNamed =
        (json['named'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, bool> parsedNamed = <String, bool>{
      for (final MapEntry<String, Object?> entry in rawNamed.entries)
        entry.key: entry.value as bool,
    };
    return CallableApi(
      minPos: json['minPos'] as int,
      maxPos: json['maxPos'] as int,
      named: parsedNamed,
      isStatic: (json['isStatic'] as bool?) ?? false,
    );
  }

  /// Minimum required positional parameter count.
  final int minPos;

  /// Maximum accepted positional parameter count.
  final int maxPos;

  /// Named parameters mapped to whether each is `required`.
  final Map<String, bool> named;

  /// Whether this callable is declared `static`.
  final bool isStatic;

  /// Returns a copy with [isStatic] set to [value].
  CallableApi withStatic(bool value) => CallableApi(
    minPos: minPos,
    maxPos: maxPos,
    named: named,
    isStatic: value,
  );

  /// Serializes this callable signature to a JSON-compatible map.
  Map<String, Object?> toJson({bool includeStatic = false}) {
    final List<String> sortedKeys = named.keys.toList()..sort();
    return <String, Object?>{
      if (includeStatic && isStatic) 'isStatic': true,
      'minPos': minPos,
      'maxPos': maxPos,
      'named': <String, Object?>{
        for (final String k in sortedKeys) k: named[k],
      },
    };
  }
}

/// Public API surface extracted for a single exported class.
final class ClassApi {
  /// Creates a [ClassApi] descriptor.
  const ClassApi({
    required this.isSealed,
    required this.constructors,
    required this.getters,
    required this.setters,
    required this.staticGetters,
    required this.staticSetters,
    required this.methods,
    required this.operators,
  });

  /// Parses a [ClassApi] from decoded JSON.
  factory ClassApi.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rawCtors =
        (json['constructors'] as Map<String, Object?>?) ??
        const <String, Object?>{};
    final Map<String, Object?> rawMethods =
        (json['methods'] as Map<String, Object?>?) ?? const <String, Object?>{};
    return ClassApi(
      isSealed: (json['isSealed'] as bool?) ?? false,
      constructors: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawCtors.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      getters: _stringList(json['getters']),
      setters: _stringList(json['setters']),
      staticGetters: _stringList(json['staticGetters']),
      staticSetters: _stringList(json['staticSetters']),
      methods: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawMethods.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      operators: _stringList(json['operators']),
    );
  }

  /// Whether the class is declared `sealed`.
  final bool isSealed;

  /// Public constructors keyed by constructor name (`""` for unnamed).
  final Map<String, CallableApi> constructors;

  /// Sorted instance readable properties (public fields and getters).
  final List<String> getters;

  /// Sorted instance writable properties (non-final fields and setters).
  final List<String> setters;

  /// Sorted static readable properties.
  final List<String> staticGetters;

  /// Sorted static writable properties.
  final List<String> staticSetters;

  /// Public methods keyed by method name.
  final Map<String, CallableApi> methods;

  /// Sorted non-Object operators (such as `[]`).
  final List<String> operators;

  /// Serializes this class API to a JSON-compatible map.
  Map<String, Object?> toJson() {
    final List<String> ctorNames = constructors.keys.toList()..sort();
    final List<String> methodNames = methods.keys.toList()..sort();
    return <String, Object?>{
      if (isSealed) 'isSealed': true,
      'constructors': <String, Object?>{
        for (final String k in ctorNames) k: constructors[k]!.toJson(),
      },
      'getters': List<String>.of(getters)..sort(),
      if (setters.isNotEmpty) 'setters': List<String>.of(setters)..sort(),
      if (staticGetters.isNotEmpty)
        'staticGetters': List<String>.of(staticGetters)..sort(),
      if (staticSetters.isNotEmpty)
        'staticSetters': List<String>.of(staticSetters)..sort(),
      'methods': <String, Object?>{
        for (final String k in methodNames)
          k: methods[k]!.toJson(includeStatic: true),
      },
      if (operators.isNotEmpty) 'operators': List<String>.of(operators)..sort(),
    };
  }
}

/// Complete public API snapshot for a Dart or Flutter package.
final class PackageApiSnapshot {
  /// Creates a [PackageApiSnapshot].
  const PackageApiSnapshot({
    required this.packageName,
    required this.version,
    required this.exports,
    required this.reExports,
    required this.sealedSubtypes,
    required this.enums,
    required this.typedefs,
    required this.functions,
    required this.classes,
  });

  /// Parses a [PackageApiSnapshot] from decoded JSON.
  factory PackageApiSnapshot.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rawSealed =
        (json['sealedSubtypes'] as Map<String, Object?>?) ??
        const <String, Object?>{};
    final Map<String, Object?> rawEnums =
        (json['enums'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, Object?> rawFns =
        (json['functions'] as Map<String, Object?>?) ??
        const <String, Object?>{};
    final Map<String, Object?> rawClasses =
        (json['classes'] as Map<String, Object?>?) ?? const <String, Object?>{};
    return PackageApiSnapshot(
      packageName: json['packageName'] as String,
      version: json['version'] as String,
      exports: _stringList(json['exports']),
      reExports: _stringList(json['reExports']),
      sealedSubtypes: <String, List<String>>{
        for (final MapEntry<String, Object?> e in rawSealed.entries)
          e.key: _stringList(e.value),
      },
      enums: <String, List<String>>{
        for (final MapEntry<String, Object?> e in rawEnums.entries)
          e.key: _stringList(e.value),
      },
      typedefs: _stringList(json['typedefs']),
      functions: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawFns.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      classes: <String, ClassApi>{
        for (final MapEntry<String, Object?> e in rawClasses.entries)
          e.key: ClassApi.fromJson(e.value as Map<String, Object?>),
      },
    );
  }

  /// Package identifier (`markdown_engine` or `markdown_engine_flutter`).
  final String packageName;

  /// Baseline or inspected version string.
  final String version;

  /// Sorted local public symbols exported by the package entrypoint.
  final List<String> exports;

  /// Sorted external package symbols re-exported by the package entrypoint.
  final List<String> reExports;

  /// Direct subtype names keyed by each `sealed` exported class name.
  final Map<String, List<String>> sealedSubtypes;

  /// Enum constant lists keyed by exported `enum` name.
  final Map<String, List<String>> enums;

  /// Sorted exported `typedef` names.
  final List<String> typedefs;

  /// Exported top-level functions keyed by function name.
  final Map<String, CallableApi> functions;

  /// Exported classes keyed by class name.
  final Map<String, ClassApi> classes;

  /// Serializes this snapshot to a JSON-compatible map.
  Map<String, Object?> toJson() {
    final List<String> sealedKeys = sealedSubtypes.keys.toList()..sort();
    final List<String> enumKeys = enums.keys.toList()..sort();
    final List<String> fnKeys = functions.keys.toList()..sort();
    final List<String> classKeys = classes.keys.toList()..sort();
    return <String, Object?>{
      'packageName': packageName,
      'version': version,
      'exports': List<String>.of(exports)..sort(),
      'reExports': List<String>.of(reExports)..sort(),
      'sealedSubtypes': <String, Object?>{
        for (final String k in sealedKeys)
          k: List<String>.of(sealedSubtypes[k]!)..sort(),
      },
      'enums': <String, Object?>{
        for (final String k in enumKeys) k: List<String>.of(enums[k]!),
      },
      'typedefs': List<String>.of(typedefs)..sort(),
      'functions': <String, Object?>{
        for (final String k in fnKeys) k: functions[k]!.toJson(),
      },
      'classes': <String, Object?>{
        for (final String k in classKeys) k: classes[k]!.toJson(),
      },
    };
  }
}

/// Compatibility diff report comparing a current [PackageApiSnapshot] against a
/// baseline [PackageApiSnapshot].
final class ApiDiffReport {
  /// Creates an [ApiDiffReport].
  const ApiDiffReport({
    required this.packageName,
    required this.breakingChanges,
    required this.additions,
  });

  /// Inspected package name.
  final String packageName;

  /// Breaking API changes relative to baseline (must be empty to pass gate).
  final List<String> breakingChanges;

  /// Non-breaking additive API changes relative to baseline.
  final List<String> additions;

  /// Whether the current API is 100% backwards-compatible with the baseline.
  bool get isCompatible => breakingChanges.isEmpty;
}

/// Extracts the public API snapshot for [packageName] from its library
/// entrypoint at [entryFilePath].
PackageApiSnapshot extractPackageApi({
  required String packageName,
  required String version,
  required String entryFilePath,
}) {
  final File entryFile = File(entryFilePath);
  if (!entryFile.existsSync()) {
    throw StateError('Missing library entrypoint: $entryFilePath');
  }
  final String libDir = entryFile.parent.path;
  final String entrySource = entryFile.readAsStringSync();
  final List<_Token> entryTokens = _tokenizeDart(entrySource);

  final Set<String> localExports = <String>{};
  final Set<String> reExports = <String>{};
  final Set<String> exportedFilePaths = <String>{};

  int i = 0;
  while (i < entryTokens.length) {
    if (entryTokens[i].kind == _TokenKind.ident &&
        entryTokens[i].text == 'export') {
      i++;
      if (i < entryTokens.length && entryTokens[i].kind == _TokenKind.string) {
        final String uri = _unquoteStringLiteral(entryTokens[i].text);
        i++;
        final List<String> shown = <String>[];
        while (i < entryTokens.length && entryTokens[i].text != ';') {
          if (entryTokens[i].kind == _TokenKind.ident &&
              entryTokens[i].text == 'show') {
            i++;
            while (i < entryTokens.length &&
                entryTokens[i].text != ';' &&
                entryTokens[i].text != 'hide') {
              if (entryTokens[i].kind == _TokenKind.ident) {
                shown.add(entryTokens[i].text);
              }
              i++;
            }
            continue;
          }
          i++;
        }
        if (uri.startsWith('package:')) {
          reExports.addAll(shown);
        } else {
          localExports.addAll(shown);
          exportedFilePaths.add('$libDir/$uri');
        }
      }
    }
    i++;
  }

  // Also scan any sibling `.dart` files under `lib/src/` to ensure no new
  // subtype of a `sealed` class slips in via an internal library file.
  final Set<String> allLibFiles = <String>{...exportedFilePaths};
  final Directory srcDir = Directory('$libDir/src');
  if (srcDir.existsSync()) {
    for (final FileSystemEntity entity in srcDir.listSync()) {
      if (entity is File && entity.path.endsWith('.dart')) {
        allLibFiles.add(entity.path);
      }
    }
  }

  final Map<String, List<String>> enums = <String, List<String>>{};
  final Set<String> typedefs = <String>{};
  final Map<String, CallableApi> functions = <String, CallableApi>{};
  final Map<String, ClassApi> classes = <String, ClassApi>{};
  final Map<String, Set<String>> supertypesByClass = <String, Set<String>>{};

  final List<String> sortedFiles = allLibFiles.toList()..sort();
  for (final String filePath in sortedFiles) {
    final File f = File(filePath);
    if (!f.existsSync()) {
      continue;
    }
    final bool isExportedFile = exportedFilePaths.contains(filePath);
    _parseSourceFile(
      source: f.readAsStringSync(),
      exportedNames: isExportedFile ? localExports : const <String>{},
      enums: enums,
      typedefs: typedefs,
      functions: functions,
      classes: classes,
      supertypesByClass: supertypesByClass,
    );
  }

  return buildSnapshotWithSealedHierarchy(
    packageName: packageName,
    version: version,
    exports: localExports.toList()..sort(),
    reExports: reExports.toList()..sort(),
    enums: enums,
    typedefs: typedefs.toList()..sort(),
    functions: functions,
    classes: classes,
    supertypesByClass: supertypesByClass,
  );
}

/// Extracts a [PackageApiSnapshot] directly from in-memory Dart [sources]
/// (`{'entry.dart': '...', 'src/a.dart': '...'}`) for fast unit testing.
PackageApiSnapshot extractPackageApiFromSources({
  required String packageName,
  required String version,
  required Map<String, String> sources,
  String entryKey = 'entry.dart',
}) {
  final String entrySource = sources[entryKey]!;
  final List<_Token> entryTokens = _tokenizeDart(entrySource);
  final Set<String> localExports = <String>{};
  final Set<String> reExports = <String>{};
  final Set<String> exportedKeys = <String>{};

  int i = 0;
  while (i < entryTokens.length) {
    if (entryTokens[i].kind == _TokenKind.ident &&
        entryTokens[i].text == 'export') {
      i++;
      if (i < entryTokens.length && entryTokens[i].kind == _TokenKind.string) {
        final String uri = _unquoteStringLiteral(entryTokens[i].text);
        i++;
        final List<String> shown = <String>[];
        while (i < entryTokens.length && entryTokens[i].text != ';') {
          if (entryTokens[i].kind == _TokenKind.ident &&
              entryTokens[i].text == 'show') {
            i++;
            while (i < entryTokens.length &&
                entryTokens[i].text != ';' &&
                entryTokens[i].text != 'hide') {
              if (entryTokens[i].kind == _TokenKind.ident) {
                shown.add(entryTokens[i].text);
              }
              i++;
            }
            continue;
          }
          i++;
        }
        if (uri.startsWith('package:')) {
          reExports.addAll(shown);
        } else {
          localExports.addAll(shown);
          exportedKeys.add(uri);
        }
      }
    }
    i++;
  }

  final Map<String, List<String>> enums = <String, List<String>>{};
  final Set<String> typedefs = <String>{};
  final Map<String, CallableApi> functions = <String, CallableApi>{};
  final Map<String, ClassApi> classes = <String, ClassApi>{};
  final Map<String, Set<String>> supertypesByClass = <String, Set<String>>{};

  for (final MapEntry<String, String> entry in sources.entries) {
    if (entry.key == entryKey) {
      continue;
    }
    _parseSourceFile(
      source: entry.value,
      exportedNames: exportedKeys.contains(entry.key)
          ? localExports
          : const <String>{},
      enums: enums,
      typedefs: typedefs,
      functions: functions,
      classes: classes,
      supertypesByClass: supertypesByClass,
    );
  }

  return buildSnapshotWithSealedHierarchy(
    packageName: packageName,
    version: version,
    exports: localExports.toList()..sort(),
    reExports: reExports.toList()..sort(),
    enums: enums,
    typedefs: typedefs.toList()..sort(),
    functions: functions,
    classes: classes,
    supertypesByClass: supertypesByClass,
  );
}

/// Builds a [PackageApiSnapshot] computing `sealedSubtypes` from
/// [supertypesByClass].
PackageApiSnapshot buildSnapshotWithSealedHierarchy({
  required String packageName,
  required String version,
  required List<String> exports,
  required List<String> reExports,
  required Map<String, List<String>> enums,
  required List<String> typedefs,
  required Map<String, CallableApi> functions,
  required Map<String, ClassApi> classes,
  required Map<String, Set<String>> supertypesByClass,
}) {
  final Map<String, List<String>> sealedSubtypes = <String, List<String>>{};
  for (final MapEntry<String, ClassApi> entry in classes.entries) {
    if (!entry.value.isSealed) {
      continue;
    }
    final String sealedName = entry.key;
    final List<String> subs = <String>[];
    for (final MapEntry<String, Set<String>> sub in supertypesByClass.entries) {
      if (sub.value.contains(sealedName)) {
        subs.add(sub.key);
      }
    }
    subs.sort();
    sealedSubtypes[sealedName] = subs;
  }

  return PackageApiSnapshot(
    packageName: packageName,
    version: version,
    exports: exports,
    reExports: reExports,
    sealedSubtypes: sealedSubtypes,
    enums: enums,
    typedefs: typedefs,
    functions: functions,
    classes: classes,
  );
}

/// Compares [current] against [baseline] and reports any breaking removals,
/// narrowed signatures, or new subtypes on `sealed` classes.
ApiDiffReport diffPackageApi(
  PackageApiSnapshot baseline,
  PackageApiSnapshot current,
) {
  final List<String> breaking = <String>[];
  final List<String> additions = <String>[];

  final Set<String> currExports = current.exports.toSet();
  final Set<String> baseExports = baseline.exports.toSet();
  for (final String sym in baseline.exports) {
    if (!currExports.contains(sym)) {
      breaking.add('Removed exported symbol `$sym`.');
    }
  }
  for (final String sym in current.exports) {
    if (!baseExports.contains(sym)) {
      additions.add('Added exported symbol `$sym`.');
    }
  }

  final Set<String> currReExports = current.reExports.toSet();
  final Set<String> baseReExports = baseline.reExports.toSet();
  for (final String sym in baseline.reExports) {
    if (!currReExports.contains(sym)) {
      breaking.add('Removed re-exported symbol `$sym`.');
    }
  }
  for (final String sym in current.reExports) {
    if (!baseReExports.contains(sym)) {
      additions.add('Added re-exported symbol `$sym`.');
    }
  }

  // Sealed exhaustiveness check: adding OR removing a subtype of an existing
  // sealed class breaks exhaustive consumer switches or pattern matches.
  for (final MapEntry<String, List<String>> entry
      in baseline.sealedSubtypes.entries) {
    final String sealedName = entry.key;
    final Set<String> baseSubs = entry.value.toSet();
    final Set<String> currSubs =
        (current.sealedSubtypes[sealedName] ?? const <String>[]).toSet();
    for (final String addedSub in currSubs) {
      if (!baseSubs.contains(addedSub)) {
        breaking.add(
          'Added new subtype `$addedSub` to sealed class `$sealedName` '
          '(breaks exhaustive consumer switches).',
        );
      }
    }
    for (final String removedSub in baseSubs) {
      if (!currSubs.contains(removedSub)) {
        breaking.add(
          'Removed subtype `$removedSub` from sealed class `$sealedName`.',
        );
      }
    }
  }

  // Enums.
  for (final MapEntry<String, List<String>> entry in baseline.enums.entries) {
    final List<String>? currValues = current.enums[entry.key];
    if (currValues == null) {
      breaking.add('Removed exported enum `${entry.key}`.');
      continue;
    }
    final Set<String> currSet = currValues.toSet();
    final Set<String> baseSet = entry.value.toSet();
    for (final String val in entry.value) {
      if (!currSet.contains(val)) {
        breaking.add('Removed enum value `${entry.key}.$val`.');
      }
    }
    for (final String val in currValues) {
      if (!baseSet.contains(val)) {
        additions.add('Added enum value `${entry.key}.$val`.');
      }
    }
  }

  // Typedefs.
  final Set<String> currTypedefs = current.typedefs.toSet();
  for (final String td in baseline.typedefs) {
    if (!currTypedefs.contains(td)) {
      breaking.add('Removed exported typedef `$td`.');
    }
  }

  // Top-level functions.
  for (final MapEntry<String, CallableApi> entry
      in baseline.functions.entries) {
    final CallableApi? currFn = current.functions[entry.key];
    if (currFn == null) {
      breaking.add('Removed top-level function `${entry.key}`.');
      continue;
    }
    _diffCallable(
      label: 'function `${entry.key}`',
      base: entry.value,
      curr: currFn,
      breaking: breaking,
      additions: additions,
    );
  }

  // Classes.
  for (final MapEntry<String, ClassApi> entry in baseline.classes.entries) {
    final String className = entry.key;
    final ClassApi baseCls = entry.value;
    final ClassApi? currCls = current.classes[className];
    if (currCls == null) {
      breaking.add('Removed exported class `$className`.');
      continue;
    }
    if (!baseCls.isSealed && currCls.isSealed) {
      breaking.add('Changed non-sealed class `$className` to `sealed`.');
    }

    // Constructors.
    for (final MapEntry<String, CallableApi> ctor
        in baseCls.constructors.entries) {
      final String ctorLabel = ctor.key.isEmpty
          ? '$className.new'
          : '$className.${ctor.key}';
      final CallableApi? currCtor = currCls.constructors[ctor.key];
      if (currCtor == null) {
        breaking.add('Removed constructor `$ctorLabel`.');
        continue;
      }
      _diffCallable(
        label: 'constructor `$ctorLabel`',
        base: ctor.value,
        curr: currCtor,
        breaking: breaking,
        additions: additions,
      );
    }
    for (final String ctorKey in currCls.constructors.keys) {
      if (!baseCls.constructors.containsKey(ctorKey)) {
        final String ctorLabel = ctorKey.isEmpty
            ? '$className.new'
            : '$className.$ctorKey';
        additions.add('Added constructor `$ctorLabel`.');
      }
    }

    _diffMemberSet(
      className: className,
      kindLabel: 'getter',
      baseMembers: baseCls.getters,
      currMembers: currCls.getters,
      breaking: breaking,
      additions: additions,
    );
    _diffMemberSet(
      className: className,
      kindLabel: 'setter',
      baseMembers: baseCls.setters,
      currMembers: currCls.setters,
      breaking: breaking,
      additions: additions,
    );
    _diffMemberSet(
      className: className,
      kindLabel: 'static getter',
      baseMembers: baseCls.staticGetters,
      currMembers: currCls.staticGetters,
      breaking: breaking,
      additions: additions,
    );
    _diffMemberSet(
      className: className,
      kindLabel: 'static setter',
      baseMembers: baseCls.staticSetters,
      currMembers: currCls.staticSetters,
      breaking: breaking,
      additions: additions,
    );
    _diffMemberSet(
      className: className,
      kindLabel: 'operator',
      baseMembers: baseCls.operators,
      currMembers: currCls.operators,
      breaking: breaking,
      additions: additions,
    );

    // Methods.
    for (final MapEntry<String, CallableApi> m in baseCls.methods.entries) {
      final CallableApi? currMethod = currCls.methods[m.key];
      if (currMethod == null) {
        breaking.add('Removed method `$className.${m.key}`.');
        continue;
      }
      if (m.value.isStatic != currMethod.isStatic) {
        breaking.add(
          'Changed static modifier on method `$className.${m.key}`.',
        );
      }
      _diffCallable(
        label: 'method `$className.${m.key}`',
        base: m.value,
        curr: currMethod,
        breaking: breaking,
        additions: additions,
      );
    }
    for (final String methodKey in currCls.methods.keys) {
      if (!baseCls.methods.containsKey(methodKey)) {
        additions.add('Added method `$className.$methodKey`.');
      }
    }
  }

  return ApiDiffReport(
    packageName: baseline.packageName,
    breakingChanges: breaking,
    additions: additions,
  );
}

void _diffMemberSet({
  required String className,
  required String kindLabel,
  required List<String> baseMembers,
  required List<String> currMembers,
  required List<String> breaking,
  required List<String> additions,
}) {
  final Set<String> currSet = currMembers.toSet();
  final Set<String> baseSet = baseMembers.toSet();
  for (final String name in baseMembers) {
    if (!currSet.contains(name)) {
      breaking.add('Removed $kindLabel `$className.$name`.');
    }
  }
  for (final String name in currMembers) {
    if (!baseSet.contains(name)) {
      additions.add('Added $kindLabel `$className.$name`.');
    }
  }
}

void _diffCallable({
  required String label,
  required CallableApi base,
  required CallableApi curr,
  required List<String> breaking,
  required List<String> additions,
}) {
  if (curr.minPos > base.minPos) {
    breaking.add(
      'Increased required positional parameters on $label '
      '(${base.minPos} -> ${curr.minPos}).',
    );
  }
  if (curr.maxPos < base.maxPos) {
    breaking.add(
      'Reduced accepted positional parameters on $label '
      '(${base.maxPos} -> ${curr.maxPos}).',
    );
  } else if (curr.maxPos > base.maxPos && curr.minPos <= base.minPos) {
    additions.add(
      'Added optional positional parameter(s) on $label '
      '(${base.maxPos} -> ${curr.maxPos}).',
    );
  }

  for (final MapEntry<String, bool> param in base.named.entries) {
    final bool? currReq = curr.named[param.key];
    if (currReq == null) {
      breaking.add('Removed named parameter `${param.key}` from $label.');
    } else if (!param.value && currReq) {
      breaking.add(
        'Changed optional named parameter `${param.key}` to `required` on $label.',
      );
    }
  }

  for (final MapEntry<String, bool> param in curr.named.entries) {
    if (!base.named.containsKey(param.key)) {
      if (param.value) {
        breaking.add(
          'Added `required` named parameter `${param.key}` on existing $label.',
        );
      } else {
        additions.add(
          'Added optional named parameter `${param.key}` on $label.',
        );
      }
    }
  }
}

List<String> _stringList(Object? raw) {
  if (raw is! List<Object?>) {
    return const <String>[];
  }
  return raw.map((Object? e) => e as String).toList();
}

enum _TokenKind { ident, punct, arrow, string }

final class _Token {
  const _Token(this.kind, this.text);

  final _TokenKind kind;
  final String text;
}

List<_Token> _tokenizeDart(String source) {
  final List<_Token> tokens = <_Token>[];
  final int len = source.length;
  int i = 0;

  while (i < len) {
    final int cu = source.codeUnitAt(i);
    if (cu <= 0x20) {
      i++;
      continue;
    }

    // Comments.
    if (cu == 0x2F && i + 1 < len) {
      final int next = source.codeUnitAt(i + 1);
      if (next == 0x2F) {
        i += 2;
        while (i < len && source.codeUnitAt(i) != 0x0A) {
          i++;
        }
        continue;
      }
      if (next == 0x2A) {
        i += 2;
        while (i + 1 < len &&
            !(source.codeUnitAt(i) == 0x2A &&
                source.codeUnitAt(i + 1) == 0x2F)) {
          i++;
        }
        i += 2;
        continue;
      }
    }

    // Raw string literal: `r'...'`, `r"..."`, `r'''...'''`, `r"""..."""`.
    if (cu == 0x72 &&
        i + 1 < len &&
        (source.codeUnitAt(i + 1) == 0x27 ||
            source.codeUnitAt(i + 1) == 0x22)) {
      final int start = i;
      i = _skipStringLiteral(source, i + 1, isRaw: true);
      tokens.add(_Token(_TokenKind.string, source.substring(start, i)));
      continue;
    }

    // Normal string literal.
    if (cu == 0x27 || cu == 0x22) {
      final int start = i;
      i = _skipStringLiteral(source, i, isRaw: false);
      tokens.add(_Token(_TokenKind.string, source.substring(start, i)));
      continue;
    }

    // Identifier.
    if (_isIdentStart(cu)) {
      final int start = i;
      i++;
      while (i < len && _isIdentPart(source.codeUnitAt(i))) {
        i++;
      }
      tokens.add(_Token(_TokenKind.ident, source.substring(start, i)));
      continue;
    }

    // Multi-char `=>` and `==`.
    if (cu == 0x3D && i + 1 < len) {
      final int next = source.codeUnitAt(i + 1);
      if (next == 0x3E) {
        tokens.add(const _Token(_TokenKind.arrow, '=>'));
        i += 2;
        continue;
      }
      if (next == 0x3D) {
        tokens.add(const _Token(_TokenKind.punct, '=='));
        i += 2;
        continue;
      }
    }

    tokens.add(_Token(_TokenKind.punct, source[i]));
    i++;
  }

  return tokens;
}

int _skipStringLiteral(String source, int quoteStart, {required bool isRaw}) {
  final int len = source.length;
  final int quoteCu = source.codeUnitAt(quoteStart);
  final bool isTriple =
      quoteStart + 2 < len &&
      source.codeUnitAt(quoteStart + 1) == quoteCu &&
      source.codeUnitAt(quoteStart + 2) == quoteCu;
  int i = quoteStart + (isTriple ? 3 : 1);

  while (i < len) {
    final int cu = source.codeUnitAt(i);
    if (!isRaw && cu == 0x5C) {
      i += 2;
      continue;
    }
    if (!isRaw &&
        cu == 0x24 &&
        i + 1 < len &&
        source.codeUnitAt(i + 1) == 0x7B) {
      // Skip balanced `${ ... }` interpolation expression, including nested strings.
      i += 2;
      int braceDepth = 1;
      while (i < len && braceDepth > 0) {
        final int ic = source.codeUnitAt(i);
        if (ic == 0x72 &&
            i + 1 < len &&
            (source.codeUnitAt(i + 1) == 0x27 ||
                source.codeUnitAt(i + 1) == 0x22)) {
          i = _skipStringLiteral(source, i + 1, isRaw: true);
          continue;
        }
        if (ic == 0x27 || ic == 0x22) {
          i = _skipStringLiteral(source, i, isRaw: false);
          continue;
        }
        if (ic == 0x7B) {
          braceDepth++;
        } else if (ic == 0x7D) {
          braceDepth--;
        }
        i++;
      }
      continue;
    }
    if (isTriple) {
      if (cu == quoteCu &&
          i + 2 < len &&
          source.codeUnitAt(i + 1) == quoteCu &&
          source.codeUnitAt(i + 2) == quoteCu) {
        return i + 3;
      }
    } else if (cu == quoteCu) {
      return i + 1;
    }
    i++;
  }
  return len;
}

bool _isIdentStart(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) ||
    (cu >= 0x61 && cu <= 0x7A) ||
    cu == 0x5F ||
    cu == 0x24;

bool _isIdentPart(int cu) => _isIdentStart(cu) || (cu >= 0x30 && cu <= 0x39);

String _unquoteStringLiteral(String raw) {
  String s = raw;
  if (s.startsWith('r')) {
    s = s.substring(1);
  }
  if (s.startsWith("'''") || s.startsWith('"""')) {
    return s.substring(3, s.length - 3);
  }
  return s.substring(1, s.length - 1);
}

const Set<String> _topClassModifiers = <String>{
  'abstract',
  'sealed',
  'final',
  'base',
  'interface',
  'mixin',
};

const Set<String> _memberModifiers = <String>{
  'static',
  'const',
  'final',
  'late',
  'covariant',
  'external',
  'factory',
};

void _parseSourceFile({
  required String source,
  required Set<String> exportedNames,
  required Map<String, List<String>> enums,
  required Set<String> typedefs,
  required Map<String, CallableApi> functions,
  required Map<String, ClassApi> classes,
  required Map<String, Set<String>> supertypesByClass,
}) {
  final List<_Token> tokens = _tokenizeDart(source);
  int i = 0;

  while (i < tokens.length) {
    i = _skipAnnotations(tokens, i);
    if (i >= tokens.length) {
      break;
    }

    // Skip directives (`import`, `export`, `part`, `library`).
    final String word = tokens[i].text;
    if (tokens[i].kind == _TokenKind.ident &&
        (word == 'import' ||
            word == 'export' ||
            word == 'part' ||
            word == 'library')) {
      i = _skipToSemicolon(tokens, i);
      continue;
    }

    final Set<String> modifiers = <String>{};
    while (i < tokens.length &&
        tokens[i].kind == _TokenKind.ident &&
        _topClassModifiers.contains(tokens[i].text)) {
      modifiers.add(tokens[i].text);
      i++;
    }
    if (i >= tokens.length) {
      break;
    }

    // `enum Name { ... }`
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'enum') {
      i++;
      if (i < tokens.length && tokens[i].kind == _TokenKind.ident) {
        final String enumName = tokens[i].text;
        i++;
        while (i < tokens.length && tokens[i].text != '{') {
          i++;
        }
        if (i < tokens.length && tokens[i].text == '{') {
          final int bodyEnd = _findMatchingBrace(tokens, i);
          if (exportedNames.contains(enumName)) {
            enums[enumName] = _parseEnumConstants(tokens, i + 1, bodyEnd);
          }
          i = bodyEnd + 1;
          continue;
        }
      }
    }

    // `typedef Name ...;`
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'typedef') {
      i++;
      if (i < tokens.length && tokens[i].kind == _TokenKind.ident) {
        final String tdName = tokens[i].text;
        if (exportedNames.contains(tdName)) {
          typedefs.add(tdName);
        }
      }
      i = _skipToSemicolon(tokens, i);
      continue;
    }

    // `class Name ... { ... }`
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'class') {
      i++;
      if (i < tokens.length && tokens[i].kind == _TokenKind.ident) {
        final String className = tokens[i].text;
        i++;
        final int headerStart = i;
        while (i < tokens.length &&
            tokens[i].text != '{' &&
            tokens[i].text != ';') {
          i++;
        }
        supertypesByClass[className] = _extractSupertypes(
          tokens,
          headerStart,
          i,
        );
        if (i < tokens.length && tokens[i].text == '{') {
          final int bodyEnd = _findMatchingBrace(tokens, i);
          if (exportedNames.contains(className)) {
            classes[className] = _parseClassBody(
              tokens: tokens,
              bodyStart: i + 1,
              bodyEnd: bodyEnd,
              className: className,
              isSealed: modifiers.contains('sealed'),
              isAbstract: modifiers.contains('abstract'),
            );
          }
          i = bodyEnd + 1;
          continue;
        }
      }
    }

    // `mixin Name ... { ... }` or `extension ... { ... }`
    if (modifiers.contains('mixin') ||
        (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'extension')) {
      while (i < tokens.length &&
          tokens[i].text != '{' &&
          tokens[i].text != ';') {
        i++;
      }
      if (i < tokens.length && tokens[i].text == '{') {
        i = _findMatchingBrace(tokens, i) + 1;
      } else {
        i++;
      }
      continue;
    }

    // Top-level function or variable declaration.
    final int nextEnd = _scanTopLevelDeclaration(
      tokens: tokens,
      start: i,
      exportedNames: exportedNames,
      functions: functions,
    );
    i = nextEnd;
  }
}

int _scanTopLevelDeclaration({
  required List<_Token> tokens,
  required int start,
  required Set<String> exportedNames,
  required Map<String, CallableApi> functions,
}) {
  int i = start;
  int parenDepth = 0;
  int lastCloseParen = -1;
  int openParenForLastClose = -1;
  final List<int> parenStack = <int>[];

  while (i < tokens.length) {
    final String t = tokens[i].text;
    if (t == '(') {
      parenStack.add(i);
      parenDepth++;
    } else if (t == ')' && parenDepth > 0) {
      parenDepth--;
      openParenForLastClose = parenStack.removeLast();
      if (parenDepth == 0) {
        lastCloseParen = i;
      }
    } else if (parenDepth == 0) {
      if (t == '=') {
        return _skipToSemicolon(tokens, i + 1);
      }
      if (t == '{' || tokens[i].kind == _TokenKind.arrow || t == ';') {
        if (lastCloseParen != -1 && openParenForLastClose > start) {
          final String? fnName = _identBeforeParamList(
            tokens,
            start,
            openParenForLastClose,
          );
          if (fnName != null && exportedNames.contains(fnName)) {
            functions[fnName] = _parseParamList(
              tokens,
              openParenForLastClose,
              lastCloseParen,
            );
          }
        }
        if (t == '{') {
          return _findMatchingBrace(tokens, i) + 1;
        }
        if (tokens[i].kind == _TokenKind.arrow) {
          return _skipToSemicolon(tokens, i + 1);
        }
        return i + 1;
      }
    }
    i++;
  }
  return tokens.length;
}

Set<String> _extractSupertypes(List<_Token> tokens, int start, int end) {
  final Set<String> result = <String>{};
  int angleDepth = 0;
  bool collecting = false;
  for (int i = start; i < end; i++) {
    final String t = tokens[i].text;
    if (t == '<') {
      angleDepth++;
      continue;
    }
    if (t == '>' && angleDepth > 0) {
      angleDepth--;
      continue;
    }
    if (angleDepth > 0) {
      continue;
    }
    if (tokens[i].kind == _TokenKind.ident &&
        (t == 'extends' || t == 'implements' || t == 'with')) {
      collecting = true;
      continue;
    }
    if (collecting && tokens[i].kind == _TokenKind.ident) {
      result.add(t);
    }
  }
  return result;
}

List<String> _parseEnumConstants(List<_Token> tokens, int start, int end) {
  final List<String> values = <String>[];
  int i = start;
  while (i < end && tokens[i].text != ';') {
    i = _skipAnnotations(tokens, i, limit: end);
    if (i >= end || tokens[i].text == ';') {
      break;
    }
    if (tokens[i].kind == _TokenKind.ident) {
      values.add(tokens[i].text);
      i++;
      while (i < end && tokens[i].text != ',' && tokens[i].text != ';') {
        if (tokens[i].text == '(') {
          i = _findMatchingParen(tokens, i) + 1;
        } else {
          i++;
        }
      }
      if (i < end && tokens[i].text == ',') {
        i++;
      }
      continue;
    }
    i++;
  }
  return values;
}

ClassApi _parseClassBody({
  required List<_Token> tokens,
  required int bodyStart,
  required int bodyEnd,
  required String className,
  required bool isSealed,
  required bool isAbstract,
}) {
  final Map<String, CallableApi> constructors = <String, CallableApi>{};
  final Set<String> getters = <String>{};
  final Set<String> setters = <String>{};
  final Set<String> staticGetters = <String>{};
  final Set<String> staticSetters = <String>{};
  final Map<String, CallableApi> methods = <String, CallableApi>{};
  final Set<String> operators = <String>{};
  bool sawAnyConstructor = false;

  int i = bodyStart;
  while (i < bodyEnd) {
    if (tokens[i].text == ';') {
      i++;
      continue;
    }
    i = _skipAnnotations(tokens, i, limit: bodyEnd);
    if (i >= bodyEnd) {
      break;
    }

    final Set<String> mods = <String>{};
    while (i < bodyEnd &&
        tokens[i].kind == _TokenKind.ident &&
        _memberModifiers.contains(tokens[i].text)) {
      mods.add(tokens[i].text);
      i++;
    }
    if (i >= bodyEnd) {
      break;
    }

    final bool isStatic = mods.contains('static');
    final bool isFinal = mods.contains('final');
    final bool isConst = mods.contains('const');

    // 1. Constructor: `[const] [factory] ClassName(...)` or `ClassName.named(...)`.
    if (!isStatic &&
        tokens[i].kind == _TokenKind.ident &&
        tokens[i].text == className &&
        i + 1 < bodyEnd &&
        (tokens[i + 1].text == '(' || tokens[i + 1].text == '.')) {
      sawAnyConstructor = true;
      String ctorName = '';
      int pStart = i + 1;
      if (tokens[i + 1].text == '.') {
        ctorName = tokens[i + 2].text;
        pStart = i + 3;
      }
      final int pEnd = _findMatchingParen(tokens, pStart);
      final CallableApi sig = _parseParamList(tokens, pStart, pEnd);
      i = _skipConstructorTail(tokens, pEnd + 1, bodyEnd);
      if (!ctorName.startsWith('_')) {
        constructors[ctorName] = sig;
      }
      continue;
    }

    // Scan member header up to first top-level `{`, `=>`, `=`, or `;`.
    final int memberStart = i;
    int parenDepth = 0;
    int lastCloseParen = -1;
    int openParenForLastClose = -1;
    final List<int> parenStack = <int>[];
    int operatorIdx = -1;

    while (i < bodyEnd) {
      final String t = tokens[i].text;
      if (parenDepth == 0 &&
          tokens[i].kind == _TokenKind.ident &&
          t == 'operator') {
        operatorIdx = i;
      }
      if (t == '(') {
        parenStack.add(i);
        parenDepth++;
      } else if (t == ')' && parenDepth > 0) {
        parenDepth--;
        openParenForLastClose = parenStack.removeLast();
        if (parenDepth == 0) {
          lastCloseParen = i;
        }
      } else if (parenDepth == 0 &&
          (t == '{' ||
              tokens[i].kind == _TokenKind.arrow ||
              t == '=' ||
              t == ';')) {
        break;
      }
      i++;
    }

    if (i >= bodyEnd) {
      break;
    }

    final String delim = tokens[i].text;

    // 2. Operator: `... operator <op>(...)`
    if (operatorIdx != -1 && openParenForLastClose > operatorIdx) {
      final StringBuffer opBuf = StringBuffer();
      for (int k = operatorIdx + 1; k < openParenForLastClose; k++) {
        opBuf.write(tokens[k].text);
      }
      final String opName = opBuf.toString();
      if (opName != '==') {
        operators.add(opName);
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 3. Getter: `... get <name>` followed directly by `{`, `=>`, or `;`.
    if (delim != '=' &&
        i - 2 >= memberStart &&
        tokens[i - 2].kind == _TokenKind.ident &&
        tokens[i - 2].text == 'get' &&
        tokens[i - 1].kind == _TokenKind.ident) {
      final String getterName = tokens[i - 1].text;
      if (!getterName.startsWith('_') &&
          getterName != 'hashCode' &&
          getterName != 'runtimeType') {
        (isStatic ? staticGetters : getters).add(getterName);
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 4. Setter: `... set <name>(...)`
    if (delim != '=' &&
        lastCloseParen != -1 &&
        openParenForLastClose - 2 >= memberStart &&
        tokens[openParenForLastClose - 2].kind == _TokenKind.ident &&
        tokens[openParenForLastClose - 2].text == 'set' &&
        tokens[openParenForLastClose - 1].kind == _TokenKind.ident) {
      final String setterName = tokens[openParenForLastClose - 1].text;
      if (!setterName.startsWith('_')) {
        (isStatic ? staticSetters : setters).add(setterName);
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 5. Method: delimiter is `{`, `=>`, or `;`, and effective token before
    //    delimiter (ignoring `async` / `sync` / `*`) is `)`.
    int beforeDelim = i - 1;
    while (beforeDelim >= memberStart &&
        (tokens[beforeDelim].text == '*' ||
            tokens[beforeDelim].text == 'async' ||
            tokens[beforeDelim].text == 'sync')) {
      beforeDelim--;
    }
    if (delim != '=' && beforeDelim == lastCloseParen && lastCloseParen != -1) {
      final String? methodName = _identBeforeParamList(
        tokens,
        memberStart,
        openParenForLastClose,
      );
      if (methodName != null &&
          !methodName.startsWith('_') &&
          methodName != 'toString' &&
          methodName != 'noSuchMethod') {
        final CallableApi sig = _parseParamList(
          tokens,
          openParenForLastClose,
          lastCloseParen,
        ).withStatic(isStatic);
        methods[methodName] = sig;
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 6. Field declaration(s) ending at `;`.
    final int semiIdx = _findFieldSemicolon(tokens, memberStart, bodyEnd);
    final List<String> fieldNames = _extractFieldNames(
      tokens,
      memberStart,
      semiIdx,
    );
    for (final String fieldName in fieldNames) {
      if (fieldName.startsWith('_')) {
        continue;
      }
      (isStatic ? staticGetters : getters).add(fieldName);
      if (!isFinal && !isConst) {
        (isStatic ? staticSetters : setters).add(fieldName);
      }
    }
    i = semiIdx + 1;
  }

  if (!sawAnyConstructor && !isAbstract && !isSealed) {
    constructors[''] = const CallableApi(
      minPos: 0,
      maxPos: 0,
      named: <String, bool>{},
    );
  }

  return ClassApi(
    isSealed: isSealed,
    constructors: constructors,
    getters: getters.toList()..sort(),
    setters: setters.toList()..sort(),
    staticGetters: staticGetters.toList()..sort(),
    staticSetters: staticSetters.toList()..sort(),
    methods: methods,
    operators: operators.toList()..sort(),
  );
}

String? _identBeforeParamList(List<_Token> tokens, int start, int openParen) {
  int k = openParen - 1;
  if (k >= start && tokens[k].text == '>') {
    int angleDepth = 1;
    k--;
    while (k >= start && angleDepth > 0) {
      if (tokens[k].text == '>') {
        angleDepth++;
      } else if (tokens[k].text == '<') {
        angleDepth--;
      }
      k--;
    }
  }
  if (k >= start && tokens[k].kind == _TokenKind.ident) {
    return tokens[k].text;
  }
  return null;
}

CallableApi _parseParamList(
  List<_Token> tokens,
  int openParen,
  int closeParen,
) {
  int minPos = 0;
  int maxPos = 0;
  final Map<String, bool> named = <String, bool>{};

  int i = openParen + 1;
  bool inOptionalPositional = false;
  bool inNamed = false;

  while (i < closeParen) {
    final String t = tokens[i].text;
    if (!inNamed && !inOptionalPositional && t == '[') {
      inOptionalPositional = true;
      i++;
      continue;
    }
    if (!inNamed && !inOptionalPositional && t == '{') {
      inNamed = true;
      i++;
      continue;
    }
    if ((inOptionalPositional && t == ']') || (inNamed && t == '}')) {
      inOptionalPositional = false;
      inNamed = false;
      i++;
      continue;
    }
    if (t == ',') {
      i++;
      continue;
    }

    // Read a single parameter declaration up to `,`, `]`, or `}` at depth 0.
    i = _skipAnnotations(tokens, i, limit: closeParen);
    if (i >= closeParen ||
        tokens[i].text == ']' ||
        tokens[i].text == '}' ||
        tokens[i].text == ',') {
      continue;
    }

    final int paramStart = i;
    int pDepth = 0;
    int bDepth = 0;
    int sDepth = 0;
    int aDepth = 0;
    int eqIdx = -1;

    while (i < closeParen) {
      final String pt = tokens[i].text;
      if (pDepth == 0 && bDepth == 0 && sDepth == 0 && aDepth == 0) {
        if (pt == ',' ||
            (inOptionalPositional && pt == ']') ||
            (inNamed && pt == '}')) {
          break;
        }
        if (pt == '=' && eqIdx == -1) {
          eqIdx = i;
        }
      }
      if (pt == '(') {
        pDepth++;
      } else if (pt == ')' && pDepth > 0) {
        pDepth--;
      } else if (pt == '{') {
        bDepth++;
      } else if (pt == '}' && bDepth > 0) {
        bDepth--;
      } else if (pt == '[') {
        sDepth++;
      } else if (pt == ']' && sDepth > 0) {
        sDepth--;
      } else if (eqIdx == -1 && pt == '<') {
        aDepth++;
      } else if (eqIdx == -1 && pt == '>' && aDepth > 0) {
        aDepth--;
      }
      i++;
    }

    final int declEnd = eqIdx != -1 ? eqIdx : i;
    if (declEnd <= paramStart) {
      continue;
    }

    if (inNamed) {
      bool isReq = false;
      for (int k = paramStart; k < declEnd; k++) {
        if (tokens[k].kind == _TokenKind.ident &&
            tokens[k].text == 'required') {
          isReq = true;
          break;
        }
      }
      final String? paramName = _extractParamName(tokens, paramStart, declEnd);
      if (paramName != null) {
        named[paramName] = isReq;
      }
    } else if (inOptionalPositional) {
      maxPos++;
    } else {
      minPos++;
      maxPos++;
    }
  }

  return CallableApi(minPos: minPos, maxPos: maxPos, named: named);
}

String? _extractParamName(List<_Token> tokens, int start, int end) {
  if (end <= start) {
    return null;
  }
  if (tokens[end - 1].text == ')') {
    int pDepth = 1;
    int k = end - 2;
    while (k >= start && pDepth > 0) {
      if (tokens[k].text == ')') {
        pDepth++;
      } else if (tokens[k].text == '(') {
        pDepth--;
      }
      k--;
    }
    if (k >= start && tokens[k].kind == _TokenKind.ident) {
      return tokens[k].text;
    }
  }
  for (int k = end - 1; k >= start; k--) {
    if (tokens[k].kind == _TokenKind.ident) {
      return tokens[k].text;
    }
  }
  return null;
}

int _findFieldSemicolon(List<_Token> tokens, int start, int limit) {
  int pDepth = 0;
  int bDepth = 0;
  int sDepth = 0;
  for (int i = start; i < limit; i++) {
    final String t = tokens[i].text;
    if (pDepth == 0 && bDepth == 0 && sDepth == 0 && t == ';') {
      return i;
    }
    if (t == '(') {
      pDepth++;
    } else if (t == ')' && pDepth > 0) {
      pDepth--;
    } else if (t == '{') {
      bDepth++;
    } else if (t == '}' && bDepth > 0) {
      bDepth--;
    } else if (t == '[') {
      sDepth++;
    } else if (t == ']' && sDepth > 0) {
      sDepth--;
    }
  }
  return limit;
}

List<String> _extractFieldNames(List<_Token> tokens, int start, int semiIdx) {
  final List<String> names = <String>[];
  int pDepth = 0;
  int bDepth = 0;
  int sDepth = 0;
  int aDepth = 0;
  bool inInit = false;
  int segStart = start;

  for (int i = start; i <= semiIdx && i < tokens.length; i++) {
    final String t = i == semiIdx ? ';' : tokens[i].text;
    final bool top = pDepth == 0 && bDepth == 0 && sDepth == 0 && aDepth == 0;
    if (top && !inInit && t == '=') {
      for (int k = i - 1; k >= segStart; k--) {
        if (tokens[k].kind == _TokenKind.ident) {
          names.add(tokens[k].text);
          break;
        }
      }
      inInit = true;
      continue;
    }
    if (top && (t == ',' || t == ';')) {
      if (!inInit) {
        for (int k = i - 1; k >= segStart; k--) {
          if (tokens[k].kind == _TokenKind.ident) {
            names.add(tokens[k].text);
            break;
          }
        }
      }
      inInit = false;
      segStart = i + 1;
      continue;
    }
    if (t == '(') {
      pDepth++;
    } else if (t == ')' && pDepth > 0) {
      pDepth--;
    } else if (t == '{') {
      bDepth++;
    } else if (t == '}' && bDepth > 0) {
      bDepth--;
    } else if (t == '[') {
      sDepth++;
    } else if (t == ']' && sDepth > 0) {
      sDepth--;
    } else if (!inInit && pDepth == 0 && bDepth == 0 && sDepth == 0) {
      if (t == '<') {
        aDepth++;
      } else if (t == '>' && aDepth > 0) {
        aDepth--;
      }
    }
  }
  return names;
}

int _skipConstructorTail(List<_Token> tokens, int start, int limit) {
  int i = start;
  int pDepth = 0;
  int sDepth = 0;
  bool inInitializers = false;
  while (i < limit) {
    final String t = tokens[i].text;
    if (pDepth == 0 && sDepth == 0) {
      if (t == ':') {
        inInitializers = true;
        i++;
        continue;
      }
      if (t == ';') {
        return i + 1;
      }
      if (t == '{') {
        final String prev = i > start ? tokens[i - 1].text : '';
        final bool isMapOrSetLiteral =
            inInitializers &&
            (prev == '=' || prev == '>' || prev == 'const' || prev == '?');
        if (isMapOrSetLiteral) {
          i = _findMatchingBrace(tokens, i) + 1;
          continue;
        }
        return _findMatchingBrace(tokens, i) + 1;
      }
      if (tokens[i].kind == _TokenKind.arrow) {
        return _skipToSemicolon(tokens, i + 1, limit: limit);
      }
    }
    if (t == '(') {
      pDepth++;
    } else if (t == ')' && pDepth > 0) {
      pDepth--;
    } else if (t == '[') {
      sDepth++;
    } else if (t == ']' && sDepth > 0) {
      sDepth--;
    }
    i++;
  }
  return limit;
}

int _skipMemberBody(List<_Token> tokens, int delimIdx, int limit) {
  if (delimIdx >= limit) {
    return limit;
  }
  if (tokens[delimIdx].text == ';') {
    return delimIdx + 1;
  }
  if (tokens[delimIdx].text == '{') {
    return _findMatchingBrace(tokens, delimIdx) + 1;
  }
  return _skipToSemicolon(tokens, delimIdx + 1, limit: limit);
}

int _skipAnnotations(List<_Token> tokens, int start, {int? limit}) {
  final int end = limit ?? tokens.length;
  int i = start;
  while (i < end && tokens[i].text == '@') {
    i++;
    if (i < end && tokens[i].kind == _TokenKind.ident) {
      i++;
      while (i + 1 < end &&
          tokens[i].text == '.' &&
          tokens[i + 1].kind == _TokenKind.ident) {
        i += 2;
      }
    }
    if (i < end && tokens[i].text == '<') {
      int aDepth = 1;
      i++;
      while (i < end && aDepth > 0) {
        if (tokens[i].text == '<') {
          aDepth++;
        } else if (tokens[i].text == '>') {
          aDepth--;
        }
        i++;
      }
    }
    if (i < end && tokens[i].text == '(') {
      i = _findMatchingParen(tokens, i) + 1;
    }
  }
  return i;
}

int _skipToSemicolon(List<_Token> tokens, int start, {int? limit}) {
  final int end = limit ?? tokens.length;
  int pDepth = 0;
  int bDepth = 0;
  for (int i = start; i < end; i++) {
    final String t = tokens[i].text;
    if (pDepth == 0 && bDepth == 0 && t == ';') {
      return i + 1;
    }
    if (t == '(') {
      pDepth++;
    } else if (t == ')' && pDepth > 0) {
      pDepth--;
    } else if (t == '{') {
      bDepth++;
    } else if (t == '}' && bDepth > 0) {
      bDepth--;
    }
  }
  return end;
}

int _findMatchingBrace(List<_Token> tokens, int openIdx) {
  int depth = 1;
  for (int i = openIdx + 1; i < tokens.length; i++) {
    if (tokens[i].text == '{') {
      depth++;
    } else if (tokens[i].text == '}') {
      depth--;
      if (depth == 0) {
        return i;
      }
    }
  }
  return tokens.length - 1;
}

int _findMatchingParen(List<_Token> tokens, int openIdx) {
  int depth = 1;
  for (int i = openIdx + 1; i < tokens.length; i++) {
    if (tokens[i].text == '(') {
      depth++;
    } else if (tokens[i].text == ')') {
      depth--;
      if (depth == 0) {
        return i;
      }
    }
  }
  return tokens.length - 1;
}
