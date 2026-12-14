import 'dart:io';

/// Named-parameter contract (`required` modifier and static type).
final class NamedParamApi {
  /// Creates a [NamedParamApi] descriptor.
  const NamedParamApi({required this.isRequired, required this.type});

  /// Parses a [NamedParamApi] from decoded JSON.
  factory NamedParamApi.fromJson(Object? raw) {
    if (raw is bool) {
      return NamedParamApi(isRequired: raw, type: 'dynamic');
    }
    final Map<String, Object?> map = raw as Map<String, Object?>;
    return NamedParamApi(
      isRequired: (map['required'] as bool?) ?? false,
      type: (map['type'] as String?) ?? 'dynamic',
    );
  }

  /// Whether this named parameter is marked `required`.
  final bool isRequired;

  /// Canonicalized Dart type of this parameter.
  final String type;

  /// Serializes this named parameter to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'required': isRequired,
    'type': type,
  };
}

/// Signature contract for a public constructor, method, operator, or function.
final class CallableApi {
  /// Creates a [CallableApi] descriptor.
  const CallableApi({
    required this.minPos,
    required this.maxPos,
    required this.positionalTypes,
    required this.named,
    this.returnType = '',
    this.typeParams = const <String>[],
    this.isConst = false,
    this.isStatic = false,
    this.isFactory = false,
  });

  /// Parses a [CallableApi] from decoded JSON.
  factory CallableApi.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rawNamed =
        (json['named'] as Map<String, Object?>?) ?? const <String, Object?>{};
    return CallableApi(
      minPos: json['minPos'] as int,
      maxPos: json['maxPos'] as int,
      positionalTypes: _stringList(json['positionalTypes']),
      named: <String, NamedParamApi>{
        for (final MapEntry<String, Object?> entry in rawNamed.entries)
          entry.key: NamedParamApi.fromJson(entry.value),
      },
      returnType: (json['returnType'] as String?) ?? '',
      typeParams: _stringList(json['typeParams']),
      isConst: (json['isConst'] as bool?) ?? false,
      isStatic: (json['isStatic'] as bool?) ?? false,
      isFactory: (json['isFactory'] as bool?) ?? false,
    );
  }

  /// Minimum required positional parameter count.
  final int minPos;

  /// Maximum accepted positional parameter count.
  final int maxPos;

  /// Canonicalized types of positional parameters (`length == maxPos`).
  final List<String> positionalTypes;

  /// Named parameters keyed by parameter name.
  final Map<String, NamedParamApi> named;

  /// Canonicalized return type (`""` for constructors).
  final String returnType;

  /// Canonicalized type parameter declarations (`T extends Foo`).
  final List<String> typeParams;

  /// Whether this constructor is declared `const`.
  final bool isConst;

  /// Whether this callable is declared `static`.
  final bool isStatic;

  /// Whether this constructor is declared `factory`.
  final bool isFactory;

  /// Returns a copy with updated modifiers or return/parameter types.
  CallableApi copyWith({
    List<String>? positionalTypes,
    Map<String, NamedParamApi>? named,
    String? returnType,
    List<String>? typeParams,
    bool? isConst,
    bool? isStatic,
    bool? isFactory,
  }) {
    return CallableApi(
      minPos: minPos,
      maxPos: maxPos,
      positionalTypes: positionalTypes ?? this.positionalTypes,
      named: named ?? this.named,
      returnType: returnType ?? this.returnType,
      typeParams: typeParams ?? this.typeParams,
      isConst: isConst ?? this.isConst,
      isStatic: isStatic ?? this.isStatic,
      isFactory: isFactory ?? this.isFactory,
    );
  }

  /// Serializes this callable signature to a JSON-compatible map.
  Map<String, Object?> toJson({
    bool includeStatic = false,
    bool includeReturn = true,
  }) {
    final List<String> sortedKeys = named.keys.toList()..sort();
    return <String, Object?>{
      if (isConst) 'isConst': true,
      if (isFactory) 'isFactory': true,
      if (includeStatic && isStatic) 'isStatic': true,
      if (typeParams.isNotEmpty) 'typeParams': typeParams,
      if (includeReturn && returnType.isNotEmpty) 'returnType': returnType,
      'minPos': minPos,
      'maxPos': maxPos,
      if (positionalTypes.isNotEmpty) 'positionalTypes': positionalTypes,
      'named': <String, Object?>{
        for (final String k in sortedKeys) k: named[k]!.toJson(),
      },
    };
  }
}

/// Public API surface extracted for an exported class (including inherited
/// public members from superclasses and mixins).
final class ClassApi {
  /// Creates a [ClassApi] descriptor.
  const ClassApi({
    required this.isSealed,
    required this.isAbstract,
    required this.isFinal,
    required this.isInterface,
    required this.isBase,
    required this.isMixinClass,
    required this.typeParams,
    required this.superclass,
    required this.mixins,
    required this.interfaces,
    required this.publicSupertypes,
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
    final Map<String, Object?> rawOps =
        (json['operators'] as Map<String, Object?>?) ??
        const <String, Object?>{};
    return ClassApi(
      isSealed: (json['isSealed'] as bool?) ?? false,
      isAbstract: (json['isAbstract'] as bool?) ?? false,
      isFinal: (json['isFinal'] as bool?) ?? false,
      isInterface: (json['isInterface'] as bool?) ?? false,
      isBase: (json['isBase'] as bool?) ?? false,
      isMixinClass: (json['isMixinClass'] as bool?) ?? false,
      typeParams: _stringList(json['typeParams']),
      superclass: json['superclass'] as String?,
      mixins: _stringList(json['mixins']),
      interfaces: _stringList(json['interfaces']),
      publicSupertypes: _stringList(json['publicSupertypes']),
      constructors: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawCtors.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      getters: _stringMap(json['getters']),
      setters: _stringMap(json['setters']),
      staticGetters: _stringMap(json['staticGetters']),
      staticSetters: _stringMap(json['staticSetters']),
      methods: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawMethods.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      operators: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawOps.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
    );
  }

  /// Whether the class is declared `sealed`.
  final bool isSealed;

  /// Whether the class is declared `abstract` (or `sealed`).
  final bool isAbstract;

  /// Whether the class is declared `final`.
  final bool isFinal;

  /// Whether the class is declared `interface`.
  final bool isInterface;

  /// Whether the class is declared `base`.
  final bool isBase;

  /// Whether the class is declared `mixin class`.
  final bool isMixinClass;

  /// Type parameter clauses (`T extends Foo`).
  final List<String> typeParams;

  /// Direct public superclass clause (`null` when `Object` or private).
  final String? superclass;

  /// Public `with` mixin clauses.
  final List<String> mixins;

  /// Public `implements` interface clauses.
  final List<String> interfaces;

  /// Transitive closure of non-private supertype names (`extends`/`with`/`implements`).
  final List<String> publicSupertypes;

  /// Public constructors keyed by constructor name (`""` for unnamed).
  final Map<String, CallableApi> constructors;

  /// Effective instance readable properties (`name -> type`).
  final Map<String, String> getters;

  /// Effective instance writable properties (`name -> type`).
  final Map<String, String> setters;

  /// Static readable properties (`name -> type`).
  final Map<String, String> staticGetters;

  /// Static writable properties (`name -> type`).
  final Map<String, String> staticSetters;

  /// Effective public methods keyed by method name.
  final Map<String, CallableApi> methods;

  /// Effective non-equality operators keyed by operator token.
  final Map<String, CallableApi> operators;

  /// Serializes this class API to a JSON-compatible map.
  Map<String, Object?> toJson() {
    final List<String> ctorNames = constructors.keys.toList()..sort();
    final List<String> methodNames = methods.keys.toList()..sort();
    final List<String> opNames = operators.keys.toList()..sort();
    return <String, Object?>{
      if (isSealed) 'isSealed': true,
      if (isAbstract) 'isAbstract': true,
      if (isFinal) 'isFinal': true,
      if (isInterface) 'isInterface': true,
      if (isBase) 'isBase': true,
      if (isMixinClass) 'isMixinClass': true,
      if (typeParams.isNotEmpty) 'typeParams': typeParams,
      if (superclass != null && superclass!.isNotEmpty)
        'superclass': superclass,
      if (mixins.isNotEmpty) 'mixins': List<String>.of(mixins)..sort(),
      if (interfaces.isNotEmpty)
        'interfaces': List<String>.of(interfaces)..sort(),
      if (publicSupertypes.isNotEmpty)
        'publicSupertypes': List<String>.of(publicSupertypes)..sort(),
      'constructors': <String, Object?>{
        for (final String k in ctorNames)
          k: constructors[k]!.toJson(includeReturn: false),
      },
      'getters': _sortedStringMap(getters),
      if (setters.isNotEmpty) 'setters': _sortedStringMap(setters),
      if (staticGetters.isNotEmpty)
        'staticGetters': _sortedStringMap(staticGetters),
      if (staticSetters.isNotEmpty)
        'staticSetters': _sortedStringMap(staticSetters),
      'methods': <String, Object?>{
        for (final String k in methodNames)
          k: methods[k]!.toJson(includeStatic: true),
      },
      if (operators.isNotEmpty)
        'operators': <String, Object?>{
          for (final String k in opNames) k: operators[k]!.toJson(),
        },
    };
  }
}

/// Public API surface extracted for an exported `mixin`.
final class MixinApi {
  /// Creates a [MixinApi] descriptor.
  const MixinApi({
    required this.isBase,
    required this.typeParams,
    required this.onTypes,
    required this.interfaces,
    required this.getters,
    required this.setters,
    required this.staticGetters,
    required this.staticSetters,
    required this.methods,
    required this.operators,
  });

  /// Parses a [MixinApi] from decoded JSON.
  factory MixinApi.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rawMethods =
        (json['methods'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, Object?> rawOps =
        (json['operators'] as Map<String, Object?>?) ??
        const <String, Object?>{};
    return MixinApi(
      isBase: (json['isBase'] as bool?) ?? false,
      typeParams: _stringList(json['typeParams']),
      onTypes: _stringList(json['onTypes']),
      interfaces: _stringList(json['interfaces']),
      getters: _stringMap(json['getters']),
      setters: _stringMap(json['setters']),
      staticGetters: _stringMap(json['staticGetters']),
      staticSetters: _stringMap(json['staticSetters']),
      methods: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawMethods.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      operators: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawOps.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
    );
  }

  /// Whether the mixin is declared `base`.
  final bool isBase;

  /// Type parameter clauses.
  final List<String> typeParams;

  /// `on` superclass constraints.
  final List<String> onTypes;

  /// `implements` interface clauses.
  final List<String> interfaces;

  /// Effective instance getters (`name -> type`).
  final Map<String, String> getters;

  /// Effective instance setters (`name -> type`).
  final Map<String, String> setters;

  /// Static getters (`name -> type`).
  final Map<String, String> staticGetters;

  /// Static setters (`name -> type`).
  final Map<String, String> staticSetters;

  /// Effective methods.
  final Map<String, CallableApi> methods;

  /// Effective operators.
  final Map<String, CallableApi> operators;

  /// Serializes this mixin API to JSON.
  Map<String, Object?> toJson() {
    final List<String> methodNames = methods.keys.toList()..sort();
    final List<String> opNames = operators.keys.toList()..sort();
    return <String, Object?>{
      if (isBase) 'isBase': true,
      if (typeParams.isNotEmpty) 'typeParams': typeParams,
      if (onTypes.isNotEmpty) 'onTypes': List<String>.of(onTypes)..sort(),
      if (interfaces.isNotEmpty)
        'interfaces': List<String>.of(interfaces)..sort(),
      'getters': _sortedStringMap(getters),
      if (setters.isNotEmpty) 'setters': _sortedStringMap(setters),
      if (staticGetters.isNotEmpty)
        'staticGetters': _sortedStringMap(staticGetters),
      if (staticSetters.isNotEmpty)
        'staticSetters': _sortedStringMap(staticSetters),
      'methods': <String, Object?>{
        for (final String k in methodNames)
          k: methods[k]!.toJson(includeStatic: true),
      },
      if (operators.isNotEmpty)
        'operators': <String, Object?>{
          for (final String k in opNames) k: operators[k]!.toJson(),
        },
    };
  }
}

/// Public API surface extracted for an exported `extension`.
final class ExtensionApi {
  /// Creates an [ExtensionApi] descriptor.
  const ExtensionApi({
    required this.typeParams,
    required this.onType,
    required this.getters,
    required this.setters,
    required this.staticGetters,
    required this.staticSetters,
    required this.methods,
    required this.operators,
  });

  /// Parses an [ExtensionApi] from decoded JSON.
  factory ExtensionApi.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rawMethods =
        (json['methods'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, Object?> rawOps =
        (json['operators'] as Map<String, Object?>?) ??
        const <String, Object?>{};
    return ExtensionApi(
      typeParams: _stringList(json['typeParams']),
      onType: (json['onType'] as String?) ?? '',
      getters: _stringMap(json['getters']),
      setters: _stringMap(json['setters']),
      staticGetters: _stringMap(json['staticGetters']),
      staticSetters: _stringMap(json['staticSetters']),
      methods: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawMethods.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      operators: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawOps.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
    );
  }

  /// Type parameter clauses.
  final List<String> typeParams;

  /// Target `on` type expression.
  final String onType;

  /// Extension instance getters (`name -> type`).
  final Map<String, String> getters;

  /// Extension instance setters (`name -> type`).
  final Map<String, String> setters;

  /// Extension static getters (`name -> type`).
  final Map<String, String> staticGetters;

  /// Extension static setters (`name -> type`).
  final Map<String, String> staticSetters;

  /// Extension methods.
  final Map<String, CallableApi> methods;

  /// Extension operators.
  final Map<String, CallableApi> operators;

  /// Serializes this extension API to JSON.
  Map<String, Object?> toJson() {
    final List<String> methodNames = methods.keys.toList()..sort();
    final List<String> opNames = operators.keys.toList()..sort();
    return <String, Object?>{
      if (typeParams.isNotEmpty) 'typeParams': typeParams,
      'onType': onType,
      'getters': _sortedStringMap(getters),
      if (setters.isNotEmpty) 'setters': _sortedStringMap(setters),
      if (staticGetters.isNotEmpty)
        'staticGetters': _sortedStringMap(staticGetters),
      if (staticSetters.isNotEmpty)
        'staticSetters': _sortedStringMap(staticSetters),
      'methods': <String, Object?>{
        for (final String k in methodNames)
          k: methods[k]!.toJson(includeStatic: true),
      },
      if (operators.isNotEmpty)
        'operators': <String, Object?>{
          for (final String k in opNames) k: operators[k]!.toJson(),
        },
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
    required this.topGetters,
    required this.topSetters,
    required this.functions,
    required this.classes,
    required this.mixins,
    required this.extensions,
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
    final Map<String, Object?> rawMixins =
        (json['mixins'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, Object?> rawExtensions =
        (json['extensions'] as Map<String, Object?>?) ??
        const <String, Object?>{};

    final Object? rawTypedefs = json['typedefs'];
    final Map<String, String> parsedTypedefs = <String, String>{};
    if (rawTypedefs is Map<String, Object?>) {
      for (final MapEntry<String, Object?> e in rawTypedefs.entries) {
        parsedTypedefs[e.key] = (e.value as String?) ?? '';
      }
    } else if (rawTypedefs is List<Object?>) {
      for (final Object? item in rawTypedefs) {
        parsedTypedefs[item as String] = '';
      }
    }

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
      typedefs: parsedTypedefs,
      topGetters: _stringMap(json['topGetters']),
      topSetters: _stringMap(json['topSetters']),
      functions: <String, CallableApi>{
        for (final MapEntry<String, Object?> e in rawFns.entries)
          e.key: CallableApi.fromJson(e.value as Map<String, Object?>),
      },
      classes: <String, ClassApi>{
        for (final MapEntry<String, Object?> e in rawClasses.entries)
          e.key: ClassApi.fromJson(e.value as Map<String, Object?>),
      },
      mixins: <String, MixinApi>{
        for (final MapEntry<String, Object?> e in rawMixins.entries)
          e.key: MixinApi.fromJson(e.value as Map<String, Object?>),
      },
      extensions: <String, ExtensionApi>{
        for (final MapEntry<String, Object?> e in rawExtensions.entries)
          e.key: ExtensionApi.fromJson(e.value as Map<String, Object?>),
      },
    );
  }

  /// Package identifier (`markdown_engine` or `markdown_engine_flutter`).
  final String packageName;

  /// Baseline or inspected version string.
  final String version;

  /// Sorted local public symbols exported by the package entrypoint.
  final List<String> exports;

  /// Sorted external package symbols (or bare export URIs) re-exported by the entrypoint.
  final List<String> reExports;

  /// The subtypes an exhaustive `switch` over each `sealed` exported class
  /// must name (its direct subtypes, and descending through `sealed`
  /// subtypes only), keyed by that class's name.
  final Map<String, List<String>> sealedSubtypes;

  /// Enum constant lists keyed by exported `enum` name.
  final Map<String, List<String>> enums;

  /// Canonicalized typedef signatures keyed by exported `typedef` name.
  final Map<String, String> typedefs;

  /// Exported top-level readable properties/constants (`name -> type`).
  final Map<String, String> topGetters;

  /// Exported top-level writable variables/setters (`name -> type`).
  final Map<String, String> topSetters;

  /// Exported top-level functions keyed by function name.
  final Map<String, CallableApi> functions;

  /// Exported classes keyed by class name.
  final Map<String, ClassApi> classes;

  /// Exported mixins keyed by mixin name.
  final Map<String, MixinApi> mixins;

  /// Exported extensions keyed by extension name.
  final Map<String, ExtensionApi> extensions;

  /// Serializes this snapshot to a JSON-compatible map.
  Map<String, Object?> toJson() {
    final List<String> sealedKeys = sealedSubtypes.keys.toList()..sort();
    final List<String> enumKeys = enums.keys.toList()..sort();
    final List<String> fnKeys = functions.keys.toList()..sort();
    final List<String> classKeys = classes.keys.toList()..sort();
    final List<String> mixinKeys = mixins.keys.toList()..sort();
    final List<String> extKeys = extensions.keys.toList()..sort();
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
      'typedefs': _sortedStringMap(typedefs),
      if (topGetters.isNotEmpty) 'topGetters': _sortedStringMap(topGetters),
      if (topSetters.isNotEmpty) 'topSetters': _sortedStringMap(topSetters),
      'functions': <String, Object?>{
        for (final String k in fnKeys) k: functions[k]!.toJson(),
      },
      'classes': <String, Object?>{
        for (final String k in classKeys) k: classes[k]!.toJson(),
      },
      if (mixins.isNotEmpty)
        'mixins': <String, Object?>{
          for (final String k in mixinKeys) k: mixins[k]!.toJson(),
        },
      if (extensions.isNotEmpty)
        'extensions': <String, Object?>{
          for (final String k in extKeys) k: extensions[k]!.toJson(),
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
/// entrypoint at [entryFilePath], recursively scanning all `.dart` files under
/// `lib/`.
PackageApiSnapshot extractPackageApi({
  required String packageName,
  required String version,
  required String entryFilePath,
}) {
  final File entryFile = File(entryFilePath);
  if (!entryFile.existsSync()) {
    throw StateError('Missing library entrypoint: $entryFilePath');
  }
  final String libDir = _normalizeSlashes(entryFile.parent.path);
  final String entryNormalized = _normalizeSlashes(entryFile.path);
  final String entryRelKey = entryNormalized.startsWith('$libDir/')
      ? entryNormalized.substring(libDir.length + 1)
      : entryFile.uri.pathSegments.last;

  final Map<String, String> sources = <String, String>{};
  final List<FileSystemEntity> entities = Directory(
    libDir,
  ).listSync(recursive: true);
  for (final FileSystemEntity entity in entities) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    final String norm = _normalizeSlashes(entity.path);
    final String relKey = norm.startsWith('$libDir/')
        ? norm.substring(libDir.length + 1)
        : norm;
    sources[relKey] = entity.readAsStringSync();
  }
  sources.putIfAbsent(entryRelKey, () => entryFile.readAsStringSync());

  // Also load sibling monorepo `packages/*/lib/` sources so cross-package
  // bare re-exports and inherited members from `markdown_engine` resolve cleanly.
  final Map<String, Map<String, String>> externalPackages =
      <String, Map<String, String>>{};
  final Directory packagesParent = entryFile.parent.parent.parent;
  if (packagesParent.existsSync()) {
    for (final FileSystemEntity child in packagesParent.listSync()) {
      if (child is! Directory) {
        continue;
      }
      final String siblingName = child.uri.pathSegments
          .where((String s) => s.isNotEmpty)
          .last;
      if (siblingName == packageName) {
        continue;
      }
      final Directory siblingLib = Directory('${child.path}/lib');
      if (!siblingLib.existsSync()) {
        continue;
      }
      final String sibRoot = _normalizeSlashes(siblingLib.path);
      final Map<String, String> sibSources = <String, String>{};
      for (final FileSystemEntity f in siblingLib.listSync(recursive: true)) {
        if (f is File && f.path.endsWith('.dart')) {
          final String norm = _normalizeSlashes(f.path);
          final String rel = norm.startsWith('$sibRoot/')
              ? norm.substring(sibRoot.length + 1)
              : norm;
          sibSources[rel] = f.readAsStringSync();
        }
      }
      externalPackages[siblingName] = sibSources;
    }
  }

  return extractPackageApiFromSources(
    packageName: packageName,
    version: version,
    sources: sources,
    entryKey: entryRelKey,
    externalPackageSources: externalPackages,
  );
}

/// Extracts a [PackageApiSnapshot] directly from in-memory Dart [sources]
/// (`{'entry.dart': '...', 'src/a.dart': '...'}`).
PackageApiSnapshot extractPackageApiFromSources({
  required String packageName,
  required String version,
  required Map<String, String> sources,
  String entryKey = 'entry.dart',
  Map<String, Map<String, String>> externalPackageSources =
      const <String, Map<String, String>>{},
}) {
  if (!sources.containsKey(entryKey)) {
    throw StateError('Missing entry source `$entryKey` for $packageName.');
  }

  // 1. Parse every file in `sources` (including subdirectories and unexported
  //    files) so we have all declarations, fields, inheritance clauses, and
  //    sealed subtypes across the entire package.
  final Map<String, _ParsedFile> parsedFiles = <String, _ParsedFile>{};
  final List<String> sortedKeys = sources.keys.toList()..sort();
  for (final String key in sortedKeys) {
    parsedFiles[key] = _parseDartSourceUnit(sources[key]!);
  }

  final Map<String, Map<String, _ParsedFile>> parsedExternal =
      <String, Map<String, _ParsedFile>>{};
  for (final MapEntry<String, Map<String, String>> pkg
      in externalPackageSources.entries) {
    final Map<String, _ParsedFile> extMap = <String, _ParsedFile>{};
    for (final MapEntry<String, String> f in pkg.value.entries) {
      extMap[f.key] = _parseDartSourceUnit(f.value);
    }
    parsedExternal[pkg.key] = extMap;
  }

  // 2. Walk the export graph starting at `entryKey`, supporting bare `export`,
  //    `show`, `hide`, and transitive local/sibling exports.
  final Set<String> localExports = <String>{};
  final Set<String> reExports = <String>{};
  final Map<String, Set<String>> exportedSymbolsByFile =
      <String, Set<String>>{};

  void collectFromLocalFile(
    String fileKey,
    bool Function(String) filter,
    Set<String> visitedStack,
  ) {
    if (!visitedStack.add(fileKey)) {
      return;
    }
    final _ParsedFile? unit = parsedFiles[fileKey];
    if (unit == null) {
      visitedStack.remove(fileKey);
      return;
    }

    for (final String declared in unit.publicDeclaredNames) {
      if (filter(declared)) {
        localExports.add(declared);
        exportedSymbolsByFile
            .putIfAbsent(fileKey, () => <String>{})
            .add(declared);
      }
    }

    final String currentDir = _parentDir(fileKey);
    for (final _ExportDirective exp in unit.exports) {
      bool combinedFilter(String sym) => filter(sym) && exp.allows(sym);

      if (exp.uri.startsWith('package:') || exp.uri.startsWith('dart:')) {
        if (exp.shown != null) {
          for (final String s in exp.shown!) {
            if (combinedFilter(s)) {
              reExports.add(s);
            }
          }
        } else {
          final ({String pkg, String relPath})? pkgRef = _parsePackageUri(
            exp.uri,
          );
          if (pkgRef != null && parsedExternal.containsKey(pkgRef.pkg)) {
            final Set<String> extSyms = _collectExternalPackageExports(
              parsedExternal[pkgRef.pkg]!,
              pkgRef.relPath,
            );
            for (final String s in extSyms) {
              if (combinedFilter(s)) {
                reExports.add(s);
              }
            }
          } else {
            final String hideSuffix =
                (exp.hidden != null && exp.hidden!.isNotEmpty)
                ? ' hide ${(exp.hidden!.toList()..sort()).join(',')}'
                : '';
            reExports.add('export:${exp.uri}$hideSuffix');
          }
        }
      } else {
        final String targetKey = _resolveRelativeKey(currentDir, exp.uri);
        collectFromLocalFile(targetKey, combinedFilter, visitedStack);
      }
    }

    visitedStack.remove(fileKey);
  }

  collectFromLocalFile(
    entryKey,
    (String sym) => !sym.startsWith('_'),
    <String>{},
  );

  // 3. Index all classes and mixins across the package (and sibling packages)
  //    so we can resolve inherited public members, supertype closures, and
  //    `super.<field>` constructor parameter types.
  final Map<String, _RawClassDecl> allClasses = <String, _RawClassDecl>{};
  final Map<String, _RawMixinDecl> allMixins = <String, _RawMixinDecl>{};

  for (final Map<String, _ParsedFile> extPkg in parsedExternal.values) {
    for (final _ParsedFile unit in extPkg.values) {
      allClasses.addAll(unit.classes);
      allMixins.addAll(unit.mixins);
    }
  }
  // Package's own declarations take precedence over external ones.
  final Map<String, Set<String>> inPackageSupertypes = <String, Set<String>>{};
  final Set<String> inPackageSealed = <String>{};
  for (final _ParsedFile unit in parsedFiles.values) {
    allClasses.addAll(unit.classes);
    allMixins.addAll(unit.mixins);
    for (final MapEntry<String, _RawClassDecl> entry in unit.classes.entries) {
      inPackageSupertypes[entry.key] = entry.value.directSupertypeNames;
      if (entry.value.isSealed) {
        inPackageSealed.add(entry.key);
      }
    }
  }

  // 4. Materialize exported symbols with full member inheritance.
  final Map<String, List<String>> enums = <String, List<String>>{};
  final Map<String, String> typedefs = <String, String>{};
  final Map<String, String> topGetters = <String, String>{};
  final Map<String, String> topSetters = <String, String>{};
  final Map<String, CallableApi> functions = <String, CallableApi>{};
  final Map<String, ClassApi> classes = <String, ClassApi>{};
  final Map<String, MixinApi> mixins = <String, MixinApi>{};
  final Map<String, ExtensionApi> extensions = <String, ExtensionApi>{};

  for (final MapEntry<String, Set<String>> fileEntry
      in exportedSymbolsByFile.entries) {
    final _ParsedFile unit = parsedFiles[fileEntry.key]!;
    final Set<String> allowed = fileEntry.value;

    for (final MapEntry<String, List<String>> e in unit.enums.entries) {
      if (allowed.contains(e.key)) {
        enums[e.key] = e.value;
      }
    }
    for (final MapEntry<String, String> e in unit.typedefs.entries) {
      if (allowed.contains(e.key)) {
        typedefs[e.key] = e.value;
      }
    }
    for (final MapEntry<String, String> e in unit.topGetters.entries) {
      if (allowed.contains(e.key)) {
        topGetters[e.key] = e.value;
      }
    }
    for (final MapEntry<String, String> e in unit.topSetters.entries) {
      if (allowed.contains(e.key)) {
        topSetters[e.key] = e.value;
      }
    }
    for (final MapEntry<String, CallableApi> e in unit.functions.entries) {
      if (allowed.contains(e.key)) {
        functions[e.key] = e.value;
      }
    }
    for (final MapEntry<String, _RawClassDecl> e in unit.classes.entries) {
      if (allowed.contains(e.key)) {
        classes[e.key] = _resolveClassApi(
          e.value,
          allClasses: allClasses,
          allMixins: allMixins,
        );
      }
    }
    for (final MapEntry<String, _RawMixinDecl> e in unit.mixins.entries) {
      if (allowed.contains(e.key)) {
        mixins[e.key] = _resolveMixinApi(
          e.value,
          allClasses: allClasses,
          allMixins: allMixins,
        );
      }
    }
    for (final MapEntry<String, ExtensionApi> e in unit.extensions.entries) {
      if (allowed.contains(e.key)) {
        extensions[e.key] = e.value;
      }
    }
  }

  return _buildSnapshotWithSwitchSealedSubtypes(
    packageName: packageName,
    version: version,
    exports: localExports.toList()..sort(),
    reExports: reExports.toList()..sort(),
    enums: enums,
    typedefs: typedefs,
    topGetters: topGetters,
    topSetters: topSetters,
    functions: functions,
    classes: classes,
    mixins: mixins,
    extensions: extensions,
    inPackageSupertypes: inPackageSupertypes,
    inPackageSealed: inPackageSealed,
  );
}

/// Builds the snapshot, recording for each exported `sealed` class the
/// subtypes an exhaustive `switch` over it must name: its direct subtypes,
/// and the direct subtypes of every one of them that is itself `sealed`.
///
/// A subtype of a class that is not `sealed` is matched by that class's own
/// pattern, so it is not recorded; a library-private direct subtype is,
/// because a consumer's switch over the sealed class stops being exhaustive.
PackageApiSnapshot _buildSnapshotWithSwitchSealedSubtypes({
  required String packageName,
  required String version,
  required List<String> exports,
  required List<String> reExports,
  required Map<String, List<String>> enums,
  required Map<String, String> typedefs,
  required Map<String, String> topGetters,
  required Map<String, String> topSetters,
  required Map<String, CallableApi> functions,
  required Map<String, ClassApi> classes,
  required Map<String, MixinApi> mixins,
  required Map<String, ExtensionApi> extensions,
  required Map<String, Set<String>> inPackageSupertypes,
  required Set<String> inPackageSealed,
}) {
  final Map<String, List<String>> sealedSubtypes = <String, List<String>>{};
  for (final MapEntry<String, ClassApi> entry in classes.entries) {
    if (!entry.value.isSealed) {
      continue;
    }
    final String sealedRoot = entry.key;
    final Set<String> descendants = <String>{};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry<String, Set<String>> sub
          in inPackageSupertypes.entries) {
        if (sub.key == sealedRoot || descendants.contains(sub.key)) {
          continue;
        }
        if (sub.value.contains(sealedRoot) ||
            sub.value.any(
              (String sup) =>
                  descendants.contains(sup) && inPackageSealed.contains(sup),
            )) {
          descendants.add(sub.key);
          changed = true;
        }
      }
    }
    sealedSubtypes[sealedRoot] = descendants.toList()..sort();
  }

  return PackageApiSnapshot(
    packageName: packageName,
    version: version,
    exports: exports,
    reExports: reExports,
    sealedSubtypes: sealedSubtypes,
    enums: enums,
    typedefs: typedefs,
    topGetters: topGetters,
    topSetters: topSetters,
    functions: functions,
    classes: classes,
    mixins: mixins,
    extensions: extensions,
  );
}

/// Compares [current] against [baseline] and reports any breaking removals,
/// incompatible type or modifier changes, narrowed signatures, lost inherited
/// members, or new subtypes on `sealed` classes.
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

  // Sealed exhaustiveness check.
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

  // Typedefs (including full canonical signatures).
  for (final MapEntry<String, String> entry in baseline.typedefs.entries) {
    final String? currSig = current.typedefs[entry.key];
    if (currSig == null) {
      breaking.add('Removed exported typedef `${entry.key}`.');
      continue;
    }
    if (entry.value.isNotEmpty && currSig != entry.value) {
      breaking.add(
        'Changed signature of typedef `${entry.key}` '
        '(`${entry.value}` -> `$currSig`).',
      );
    }
  }
  for (final String td in current.typedefs.keys) {
    if (!baseline.typedefs.containsKey(td)) {
      additions.add('Added typedef `$td`.');
    }
  }

  // Top-level getters / constants / variables.
  _diffTypedMemberMap(
    ownerLabel: 'top-level',
    kindLabel: 'getter',
    baseMembers: baseline.topGetters,
    currMembers: current.topGetters,
    isSetter: false,
    breaking: breaking,
    additions: additions,
  );
  _diffTypedMemberMap(
    ownerLabel: 'top-level',
    kindLabel: 'setter',
    baseMembers: baseline.topSetters,
    currMembers: current.topSetters,
    isSetter: true,
    breaking: breaking,
    additions: additions,
  );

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
      checkReturn: true,
      breaking: breaking,
      additions: additions,
    );
  }
  for (final String fn in current.functions.keys) {
    if (!baseline.functions.containsKey(fn)) {
      additions.add('Added top-level function `$fn`.');
    }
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
    if (!baseCls.isAbstract && currCls.isAbstract) {
      breaking.add('Changed concrete class `$className` to `abstract`.');
    }
    if (!baseCls.isFinal && !baseCls.isSealed && currCls.isFinal) {
      breaking.add('Added `final` restriction to class `$className`.');
    }
    if (!baseCls.isInterface && !baseCls.isSealed && currCls.isInterface) {
      breaking.add('Added `interface` restriction to class `$className`.');
    }
    if (!baseCls.isBase &&
        !baseCls.isFinal &&
        !baseCls.isSealed &&
        currCls.isBase) {
      breaking.add('Added `base` restriction to class `$className`.');
    }
    if (baseCls.isMixinClass && !currCls.isMixinClass) {
      breaking.add('Removed `mixin` capability from class `$className`.');
    }
    if (!_listEquals(baseCls.typeParams, currCls.typeParams)) {
      breaking.add(
        'Changed type parameters on class `$className` '
        '(${baseCls.typeParams} -> ${currCls.typeParams}).',
      );
    }

    // Public supertype closure (`extends`, `with`, `implements`).
    final Set<String> currSups = currCls.publicSupertypes.toSet();
    for (final String baseSup in baseCls.publicSupertypes) {
      if (!currSups.contains(baseSup)) {
        breaking.add('Removed supertype `$baseSup` from class `$className`.');
      }
    }
    if (baseCls.superclass != null &&
        baseCls.superclass!.isNotEmpty &&
        currCls.superclass != baseCls.superclass &&
        !currSups.contains(_stripTypeArgs(baseCls.superclass!))) {
      breaking.add(
        'Changed superclass of `$className` '
        '(`${baseCls.superclass}` -> `${currCls.superclass ?? 'Object'}`).',
      );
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
        checkReturn: false,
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

    _diffTypedMemberMap(
      ownerLabel: className,
      kindLabel: 'getter',
      baseMembers: baseCls.getters,
      currMembers: currCls.getters,
      isSetter: false,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: className,
      kindLabel: 'setter',
      baseMembers: baseCls.setters,
      currMembers: currCls.setters,
      isSetter: true,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: className,
      kindLabel: 'static getter',
      baseMembers: baseCls.staticGetters,
      currMembers: currCls.staticGetters,
      isSetter: false,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: className,
      kindLabel: 'static setter',
      baseMembers: baseCls.staticSetters,
      currMembers: currCls.staticSetters,
      isSetter: true,
      breaking: breaking,
      additions: additions,
    );

    _diffCallableMap(
      ownerLabel: className,
      kindLabel: 'method',
      baseMap: baseCls.methods,
      currMap: currCls.methods,
      breaking: breaking,
      additions: additions,
    );
    _diffCallableMap(
      ownerLabel: className,
      kindLabel: 'operator',
      baseMap: baseCls.operators,
      currMap: currCls.operators,
      breaking: breaking,
      additions: additions,
    );
  }

  // Mixins.
  for (final MapEntry<String, MixinApi> entry in baseline.mixins.entries) {
    final String mixinName = entry.key;
    final MixinApi baseMix = entry.value;
    final MixinApi? currMix = current.mixins[mixinName];
    if (currMix == null) {
      breaking.add('Removed exported mixin `$mixinName`.');
      continue;
    }
    if (!baseMix.isBase && currMix.isBase) {
      breaking.add('Added `base` restriction to mixin `$mixinName`.');
    }
    if (!_listEquals(baseMix.typeParams, currMix.typeParams)) {
      breaking.add('Changed type parameters on mixin `$mixinName`.');
    }
    final Set<String> baseOn = baseMix.onTypes.toSet();
    for (final String currOn in currMix.onTypes) {
      if (!baseOn.contains(currOn)) {
        breaking.add('Added `on $currOn` constraint to mixin `$mixinName`.');
      }
    }
    final Set<String> currIfaces = currMix.interfaces.toSet();
    for (final String baseIface in baseMix.interfaces) {
      if (!currIfaces.contains(baseIface)) {
        breaking.add('Removed interface `$baseIface` from mixin `$mixinName`.');
      }
    }
    _diffTypedMemberMap(
      ownerLabel: mixinName,
      kindLabel: 'getter',
      baseMembers: baseMix.getters,
      currMembers: currMix.getters,
      isSetter: false,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: mixinName,
      kindLabel: 'setter',
      baseMembers: baseMix.setters,
      currMembers: currMix.setters,
      isSetter: true,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: mixinName,
      kindLabel: 'static getter',
      baseMembers: baseMix.staticGetters,
      currMembers: currMix.staticGetters,
      isSetter: false,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: mixinName,
      kindLabel: 'static setter',
      baseMembers: baseMix.staticSetters,
      currMembers: currMix.staticSetters,
      isSetter: true,
      breaking: breaking,
      additions: additions,
    );
    _diffCallableMap(
      ownerLabel: mixinName,
      kindLabel: 'method',
      baseMap: baseMix.methods,
      currMap: currMix.methods,
      breaking: breaking,
      additions: additions,
    );
    _diffCallableMap(
      ownerLabel: mixinName,
      kindLabel: 'operator',
      baseMap: baseMix.operators,
      currMap: currMix.operators,
      breaking: breaking,
      additions: additions,
    );
  }
  for (final String mix in current.mixins.keys) {
    if (!baseline.mixins.containsKey(mix)) {
      additions.add('Added mixin `$mix`.');
    }
  }

  // Extensions.
  for (final MapEntry<String, ExtensionApi> entry
      in baseline.extensions.entries) {
    final String extName = entry.key;
    final ExtensionApi baseExt = entry.value;
    final ExtensionApi? currExt = current.extensions[extName];
    if (currExt == null) {
      breaking.add('Removed exported extension `$extName`.');
      continue;
    }
    if (baseExt.onType != currExt.onType) {
      breaking.add(
        'Changed `on` target type of extension `$extName` '
        '(`${baseExt.onType}` -> `${currExt.onType}`).',
      );
    }
    if (!_listEquals(baseExt.typeParams, currExt.typeParams)) {
      breaking.add('Changed type parameters on extension `$extName`.');
    }
    _diffTypedMemberMap(
      ownerLabel: extName,
      kindLabel: 'getter',
      baseMembers: baseExt.getters,
      currMembers: currExt.getters,
      isSetter: false,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: extName,
      kindLabel: 'setter',
      baseMembers: baseExt.setters,
      currMembers: currExt.setters,
      isSetter: true,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: extName,
      kindLabel: 'static getter',
      baseMembers: baseExt.staticGetters,
      currMembers: currExt.staticGetters,
      isSetter: false,
      breaking: breaking,
      additions: additions,
    );
    _diffTypedMemberMap(
      ownerLabel: extName,
      kindLabel: 'static setter',
      baseMembers: baseExt.staticSetters,
      currMembers: currExt.staticSetters,
      isSetter: true,
      breaking: breaking,
      additions: additions,
    );
    _diffCallableMap(
      ownerLabel: extName,
      kindLabel: 'method',
      baseMap: baseExt.methods,
      currMap: currExt.methods,
      breaking: breaking,
      additions: additions,
    );
    _diffCallableMap(
      ownerLabel: extName,
      kindLabel: 'operator',
      baseMap: baseExt.operators,
      currMap: currExt.operators,
      breaking: breaking,
      additions: additions,
    );
  }
  for (final String ext in current.extensions.keys) {
    if (!baseline.extensions.containsKey(ext)) {
      additions.add('Added extension `$ext`.');
    }
  }

  return ApiDiffReport(
    packageName: baseline.packageName,
    breakingChanges: breaking,
    additions: additions,
  );
}

void _diffCallableMap({
  required String ownerLabel,
  required String kindLabel,
  required Map<String, CallableApi> baseMap,
  required Map<String, CallableApi> currMap,
  required List<String> breaking,
  required List<String> additions,
}) {
  for (final MapEntry<String, CallableApi> m in baseMap.entries) {
    final CallableApi? currMethod = currMap[m.key];
    if (currMethod == null) {
      breaking.add('Removed $kindLabel `$ownerLabel.${m.key}`.');
      continue;
    }
    if (m.value.isStatic != currMethod.isStatic) {
      breaking.add(
        'Changed static modifier on $kindLabel `$ownerLabel.${m.key}`.',
      );
    }
    _diffCallable(
      label: '$kindLabel `$ownerLabel.${m.key}`',
      base: m.value,
      curr: currMethod,
      checkReturn: true,
      breaking: breaking,
      additions: additions,
    );
  }
  for (final String key in currMap.keys) {
    if (!baseMap.containsKey(key)) {
      additions.add('Added $kindLabel `$ownerLabel.$key`.');
    }
  }
}

void _diffTypedMemberMap({
  required String ownerLabel,
  required String kindLabel,
  required Map<String, String> baseMembers,
  required Map<String, String> currMembers,
  required bool isSetter,
  required List<String> breaking,
  required List<String> additions,
}) {
  for (final MapEntry<String, String> entry in baseMembers.entries) {
    final String memberLabel = ownerLabel == 'top-level'
        ? entry.key
        : '$ownerLabel.${entry.key}';
    final String? currType = currMembers[entry.key];
    if (currType == null) {
      breaking.add('Removed $kindLabel `$memberLabel`.');
      continue;
    }
    if (entry.value.isNotEmpty && currType != entry.value) {
      final bool compatible = isSetter
          ? _isParameterTypeWidening(entry.value, currType)
          : false;
      if (!compatible) {
        breaking.add(
          'Changed type of $kindLabel `$memberLabel` '
          '(`${entry.value}` -> `$currType`).',
        );
      }
    }
  }
  for (final String name in currMembers.keys) {
    if (!baseMembers.containsKey(name)) {
      final String memberLabel = ownerLabel == 'top-level'
          ? name
          : '$ownerLabel.$name';
      additions.add('Added $kindLabel `$memberLabel`.');
    }
  }
}

void _diffCallable({
  required String label,
  required CallableApi base,
  required CallableApi curr,
  required bool checkReturn,
  required List<String> breaking,
  required List<String> additions,
}) {
  if (base.isConst && !curr.isConst) {
    breaking.add('Removed `const` modifier from $label.');
  } else if (!base.isConst && curr.isConst) {
    additions.add('Added `const` modifier to $label.');
  }

  if (!_listEquals(base.typeParams, curr.typeParams)) {
    breaking.add(
      'Changed type parameters on $label '
      '(${base.typeParams} -> ${curr.typeParams}).',
    );
  }

  if (checkReturn &&
      base.returnType.isNotEmpty &&
      curr.returnType != base.returnType) {
    breaking.add(
      'Changed return type on $label '
      '(`${base.returnType}` -> `${curr.returnType}`).',
    );
  }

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

  final int sharedPos =
      base.positionalTypes.length < curr.positionalTypes.length
      ? base.positionalTypes.length
      : curr.positionalTypes.length;
  for (int idx = 0; idx < sharedPos; idx++) {
    final String bType = base.positionalTypes[idx];
    final String cType = curr.positionalTypes[idx];
    if (bType.isNotEmpty &&
        bType != cType &&
        !_isParameterTypeWidening(bType, cType)) {
      breaking.add(
        'Changed positional parameter #${idx + 1} type on $label '
        '(`$bType` -> `$cType`).',
      );
    }
  }

  for (final MapEntry<String, NamedParamApi> param in base.named.entries) {
    final NamedParamApi? currParam = curr.named[param.key];
    if (currParam == null) {
      breaking.add('Removed named parameter `${param.key}` from $label.');
      continue;
    }
    if (!param.value.isRequired && currParam.isRequired) {
      breaking.add(
        'Changed optional named parameter `${param.key}` to `required` on $label.',
      );
    }
    if (param.value.type.isNotEmpty &&
        param.value.type != currParam.type &&
        !_isParameterTypeWidening(param.value.type, currParam.type)) {
      breaking.add(
        'Changed type of named parameter `${param.key}` on $label '
        '(`${param.value.type}` -> `${currParam.type}`).',
      );
    }
  }

  for (final MapEntry<String, NamedParamApi> param in curr.named.entries) {
    if (!base.named.containsKey(param.key)) {
      if (param.value.isRequired) {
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

bool _isParameterTypeWidening(String baseType, String currType) {
  if (baseType == currType) {
    return true;
  }
  if (currType == '$baseType?') {
    return true;
  }
  if (currType == 'Object?' || currType == 'dynamic') {
    return true;
  }
  return false;
}

bool _listEquals(List<String> a, List<String> b) {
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

// ---------------------------------------------------------------------------
// Export graph & inheritance resolution
// ---------------------------------------------------------------------------

final class _ExportDirective {
  const _ExportDirective({required this.uri, this.shown, this.hidden});

  final String uri;
  final Set<String>? shown;
  final Set<String>? hidden;

  bool allows(String symbol) {
    if (symbol.startsWith('_')) {
      return false;
    }
    if (shown != null && !shown!.contains(symbol)) {
      return false;
    }
    if (hidden != null && hidden!.contains(symbol)) {
      return false;
    }
    return true;
  }
}

final class _RawCtorDecl {
  const _RawCtorDecl({
    required this.api,
    required this.unresolvedThisPos,
    required this.unresolvedSuperPos,
    required this.unresolvedThisNamed,
    required this.unresolvedSuperNamed,
  });

  final CallableApi api;
  final Map<int, String> unresolvedThisPos;
  final Map<int, String> unresolvedSuperPos;
  final Set<String> unresolvedThisNamed;
  final Set<String> unresolvedSuperNamed;
}

final class _RawClassDecl {
  const _RawClassDecl({
    required this.name,
    required this.isSealed,
    required this.isAbstract,
    required this.isFinal,
    required this.isInterface,
    required this.isBase,
    required this.isMixinClass,
    required this.typeParams,
    required this.superclassClause,
    required this.mixinClauses,
    required this.interfaceClauses,
    required this.directSupertypeNames,
    required this.constructors,
    required this.allFieldTypes,
    required this.getters,
    required this.setters,
    required this.staticGetters,
    required this.staticSetters,
    required this.methods,
    required this.operators,
  });

  final String name;
  final bool isSealed;
  final bool isAbstract;
  final bool isFinal;
  final bool isInterface;
  final bool isBase;
  final bool isMixinClass;
  final List<String> typeParams;
  final String? superclassClause;
  final List<String> mixinClauses;
  final List<String> interfaceClauses;
  final Set<String> directSupertypeNames;
  final Map<String, _RawCtorDecl> constructors;
  final Map<String, String> allFieldTypes;
  final Map<String, String> getters;
  final Map<String, String> setters;
  final Map<String, String> staticGetters;
  final Map<String, String> staticSetters;
  final Map<String, CallableApi> methods;
  final Map<String, CallableApi> operators;
}

final class _RawMixinDecl {
  const _RawMixinDecl({
    required this.name,
    required this.isBase,
    required this.typeParams,
    required this.onClauses,
    required this.interfaceClauses,
    required this.getters,
    required this.setters,
    required this.staticGetters,
    required this.staticSetters,
    required this.methods,
    required this.operators,
  });

  final String name;
  final bool isBase;
  final List<String> typeParams;
  final List<String> onClauses;
  final List<String> interfaceClauses;
  final Map<String, String> getters;
  final Map<String, String> setters;
  final Map<String, String> staticGetters;
  final Map<String, String> staticSetters;
  final Map<String, CallableApi> methods;
  final Map<String, CallableApi> operators;
}

final class _ParsedFile {
  const _ParsedFile({
    required this.exports,
    required this.publicDeclaredNames,
    required this.enums,
    required this.typedefs,
    required this.topGetters,
    required this.topSetters,
    required this.functions,
    required this.classes,
    required this.mixins,
    required this.extensions,
  });

  final List<_ExportDirective> exports;
  final Set<String> publicDeclaredNames;
  final Map<String, List<String>> enums;
  final Map<String, String> typedefs;
  final Map<String, String> topGetters;
  final Map<String, String> topSetters;
  final Map<String, CallableApi> functions;
  final Map<String, _RawClassDecl> classes;
  final Map<String, _RawMixinDecl> mixins;
  final Map<String, ExtensionApi> extensions;
}

Set<String> _collectExternalPackageExports(
  Map<String, _ParsedFile> extFiles,
  String entryRelKey,
) {
  final Set<String> result = <String>{};
  void visit(String key, bool Function(String) filter, Set<String> stack) {
    if (!stack.add(key)) {
      return;
    }
    final _ParsedFile? unit = extFiles[key];
    if (unit == null) {
      stack.remove(key);
      return;
    }
    for (final String d in unit.publicDeclaredNames) {
      if (filter(d)) {
        result.add(d);
      }
    }
    final String dir = _parentDir(key);
    for (final _ExportDirective exp in unit.exports) {
      if (exp.uri.startsWith('package:') || exp.uri.startsWith('dart:')) {
        if (exp.shown != null) {
          for (final String s in exp.shown!) {
            if (filter(s) && exp.allows(s)) {
              result.add(s);
            }
          }
        }
      } else {
        visit(
          _resolveRelativeKey(dir, exp.uri),
          (String s) => filter(s) && exp.allows(s),
          stack,
        );
      }
    }
    stack.remove(key);
  }

  visit(entryRelKey, (String s) => !s.startsWith('_'), <String>{});
  return result;
}

ClassApi _resolveClassApi(
  _RawClassDecl raw, {
  required Map<String, _RawClassDecl> allClasses,
  required Map<String, _RawMixinDecl> allMixins,
}) {
  final Map<String, String> getters = <String, String>{};
  final Map<String, String> setters = <String, String>{};
  final Map<String, CallableApi> methods = <String, CallableApi>{};
  final Map<String, CallableApi> operators = <String, CallableApi>{};
  final Set<String> publicSupertypes = <String>{};

  void inheritFromMixin(String mixName, Set<String> visited) {
    if (!visited.add('mixin:$mixName')) {
      return;
    }
    if (!mixName.startsWith('_')) {
      publicSupertypes.add(mixName);
    }
    final _RawMixinDecl? mix = allMixins[mixName];
    if (mix == null) {
      final _RawClassDecl? mixCls = allClasses[mixName];
      if (mixCls != null) {
        getters.addAll(mixCls.getters);
        setters.addAll(mixCls.setters);
        for (final MapEntry<String, CallableApi> m in mixCls.methods.entries) {
          if (!m.value.isStatic) {
            methods[m.key] = m.value;
          }
        }
        operators.addAll(mixCls.operators);
      }
      return;
    }
    for (final String ifaceClause in mix.interfaceClauses) {
      final String ifaceName = _stripTypeArgs(ifaceClause);
      if (!ifaceName.startsWith('_') && ifaceName != 'Object') {
        publicSupertypes.add(ifaceName);
      }
    }
    getters.addAll(mix.getters);
    setters.addAll(mix.setters);
    for (final MapEntry<String, CallableApi> m in mix.methods.entries) {
      if (!m.value.isStatic) {
        methods[m.key] = m.value;
      }
    }
    operators.addAll(mix.operators);
  }

  void inheritFromClass(String clsName, Set<String> visited) {
    if (!visited.add('class:$clsName')) {
      return;
    }
    if (!clsName.startsWith('_') &&
        clsName != raw.name &&
        clsName != 'Object') {
      publicSupertypes.add(clsName);
    }
    final _RawClassDecl? decl = allClasses[clsName];
    if (decl == null) {
      return;
    }
    if (decl.superclassClause != null) {
      inheritFromClass(_stripTypeArgs(decl.superclassClause!), visited);
    }
    for (final String mixClause in decl.mixinClauses) {
      inheritFromMixin(_stripTypeArgs(mixClause), visited);
    }
    for (final String ifaceClause in decl.interfaceClauses) {
      final String ifaceName = _stripTypeArgs(ifaceClause);
      if (!ifaceName.startsWith('_') && ifaceName != 'Object') {
        publicSupertypes.add(ifaceName);
      }
      final _RawClassDecl? ifaceDecl = allClasses[ifaceName];
      if (ifaceDecl != null) {
        for (final String sup in ifaceDecl.directSupertypeNames) {
          if (!sup.startsWith('_') && sup != 'Object') {
            publicSupertypes.add(sup);
          }
        }
      }
    }
    getters.addAll(decl.getters);
    setters.addAll(decl.setters);
    for (final MapEntry<String, CallableApi> m in decl.methods.entries) {
      if (!m.value.isStatic) {
        methods[m.key] = m.value;
      }
    }
    operators.addAll(decl.operators);
  }

  final Set<String> visited = <String>{};
  if (raw.superclassClause != null) {
    inheritFromClass(_stripTypeArgs(raw.superclassClause!), visited);
  }
  for (final String mixClause in raw.mixinClauses) {
    inheritFromMixin(_stripTypeArgs(mixClause), visited);
  }
  for (final String ifaceClause in raw.interfaceClauses) {
    final String ifaceName = _stripTypeArgs(ifaceClause);
    if (!ifaceName.startsWith('_') && ifaceName != 'Object') {
      publicSupertypes.add(ifaceName);
    }
  }

  // Own declared members override inherited ones, and static methods are included.
  getters.addAll(raw.getters);
  setters.addAll(raw.setters);
  methods.addAll(raw.methods);
  operators.addAll(raw.operators);

  // Resolve `this.x` and `super.x` parameter types on constructors.
  final Map<String, CallableApi> resolvedCtors = <String, CallableApi>{};
  for (final MapEntry<String, _RawCtorDecl> entry in raw.constructors.entries) {
    resolvedCtors[entry.key] = _resolveConstructorParamTypes(
      entry.value,
      cls: raw,
      effectiveGetters: getters,
      allClasses: allClasses,
    );
  }

  final String? pubSuper =
      (raw.superclassClause != null &&
          !_stripTypeArgs(raw.superclassClause!).startsWith('_') &&
          raw.superclassClause != 'Object')
      ? raw.superclassClause
      : null;
  final List<String> pubMixins = raw.mixinClauses
      .where((String c) => !_stripTypeArgs(c).startsWith('_'))
      .toList();
  final List<String> pubInterfaces = raw.interfaceClauses
      .where((String c) => !_stripTypeArgs(c).startsWith('_'))
      .toList();

  return ClassApi(
    isSealed: raw.isSealed,
    isAbstract: raw.isAbstract || raw.isSealed,
    isFinal: raw.isFinal,
    isInterface: raw.isInterface,
    isBase: raw.isBase,
    isMixinClass: raw.isMixinClass,
    typeParams: raw.typeParams,
    superclass: pubSuper,
    mixins: pubMixins,
    interfaces: pubInterfaces,
    publicSupertypes: publicSupertypes.toList()..sort(),
    constructors: resolvedCtors,
    getters: getters,
    setters: setters,
    staticGetters: raw.staticGetters,
    staticSetters: raw.staticSetters,
    methods: methods,
    operators: operators,
  );
}

MixinApi _resolveMixinApi(
  _RawMixinDecl raw, {
  required Map<String, _RawClassDecl> allClasses,
  required Map<String, _RawMixinDecl> allMixins,
}) {
  final Map<String, String> getters = <String, String>{};
  final Map<String, String> setters = <String, String>{};
  final Map<String, CallableApi> methods = <String, CallableApi>{};
  final Map<String, CallableApi> operators = <String, CallableApi>{};

  for (final String onClause in raw.onClauses) {
    final String supName = _stripTypeArgs(onClause);
    final _RawClassDecl? supCls = allClasses[supName];
    if (supCls != null) {
      getters.addAll(supCls.getters);
      setters.addAll(supCls.setters);
      for (final MapEntry<String, CallableApi> m in supCls.methods.entries) {
        if (!m.value.isStatic) {
          methods[m.key] = m.value;
        }
      }
      operators.addAll(supCls.operators);
    }
    final _RawMixinDecl? supMix = allMixins[supName];
    if (supMix != null) {
      getters.addAll(supMix.getters);
      setters.addAll(supMix.setters);
      for (final MapEntry<String, CallableApi> m in supMix.methods.entries) {
        if (!m.value.isStatic) {
          methods[m.key] = m.value;
        }
      }
      operators.addAll(supMix.operators);
    }
  }

  getters.addAll(raw.getters);
  setters.addAll(raw.setters);
  methods.addAll(raw.methods);
  operators.addAll(raw.operators);

  return MixinApi(
    isBase: raw.isBase,
    typeParams: raw.typeParams,
    onTypes: raw.onClauses
        .where((String c) => !_stripTypeArgs(c).startsWith('_'))
        .toList(),
    interfaces: raw.interfaceClauses
        .where((String c) => !_stripTypeArgs(c).startsWith('_'))
        .toList(),
    getters: getters,
    setters: setters,
    staticGetters: raw.staticGetters,
    staticSetters: raw.staticSetters,
    methods: methods,
    operators: operators,
  );
}

CallableApi _resolveConstructorParamTypes(
  _RawCtorDecl rawCtor, {
  required _RawClassDecl cls,
  required Map<String, String> effectiveGetters,
  required Map<String, _RawClassDecl> allClasses,
}) {
  String lookupThisType(String name) {
    return cls.allFieldTypes[name] ?? effectiveGetters[name] ?? 'dynamic';
  }

  String lookupSuperType(String name, int? posIndex) {
    String? curSup = cls.superclassClause != null
        ? _stripTypeArgs(cls.superclassClause!)
        : null;
    final Set<String> seen = <String>{};
    while (curSup != null && seen.add(curSup)) {
      final _RawClassDecl? supDecl = allClasses[curSup];
      if (supDecl == null) {
        break;
      }
      if (supDecl.allFieldTypes.containsKey(name)) {
        return supDecl.allFieldTypes[name]!;
      }
      if (supDecl.getters.containsKey(name)) {
        return supDecl.getters[name]!;
      }
      for (final _RawCtorDecl supCtor in supDecl.constructors.values) {
        if (supCtor.api.named.containsKey(name) &&
            supCtor.api.named[name]!.type.isNotEmpty) {
          return supCtor.api.named[name]!.type;
        }
        if (posIndex != null &&
            posIndex < supCtor.api.positionalTypes.length &&
            supCtor.api.positionalTypes[posIndex].isNotEmpty) {
          return supCtor.api.positionalTypes[posIndex];
        }
      }
      curSup = supDecl.superclassClause != null
          ? _stripTypeArgs(supDecl.superclassClause!)
          : null;
    }
    return effectiveGetters[name] ?? 'dynamic';
  }

  final List<String> nextPos = List<String>.of(rawCtor.api.positionalTypes);
  for (final MapEntry<int, String> e in rawCtor.unresolvedThisPos.entries) {
    nextPos[e.key] = lookupThisType(e.value);
  }
  for (final MapEntry<int, String> e in rawCtor.unresolvedSuperPos.entries) {
    nextPos[e.key] = lookupSuperType(e.value, e.key);
  }

  final Map<String, NamedParamApi> nextNamed = Map<String, NamedParamApi>.of(
    rawCtor.api.named,
  );
  for (final String name in rawCtor.unresolvedThisNamed) {
    final NamedParamApi prev = nextNamed[name]!;
    nextNamed[name] = NamedParamApi(
      isRequired: prev.isRequired,
      type: lookupThisType(name),
    );
  }
  for (final String name in rawCtor.unresolvedSuperNamed) {
    final NamedParamApi prev = nextNamed[name]!;
    nextNamed[name] = NamedParamApi(
      isRequired: prev.isRequired,
      type: lookupSuperType(name, null),
    );
  }

  return rawCtor.api.copyWith(positionalTypes: nextPos, named: nextNamed);
}

// ---------------------------------------------------------------------------
// Tokenizer & Dart declaration parser
// ---------------------------------------------------------------------------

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

    // Raw string literal.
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

    // Multi-char `=>`, `==`, `<=`, `>=`, `~/`.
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
    if (cu == 0x7E && i + 1 < len && source.codeUnitAt(i + 1) == 0x2F) {
      tokens.add(const _Token(_TokenKind.punct, '~/'));
      i += 2;
      continue;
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

_ParsedFile _parseDartSourceUnit(String source) {
  final List<_Token> tokens = _tokenizeDart(source);
  final List<_ExportDirective> exports = <_ExportDirective>[];
  final Set<String> publicDeclared = <String>{};
  final Map<String, List<String>> enums = <String, List<String>>{};
  final Map<String, String> typedefs = <String, String>{};
  final Map<String, String> topGetters = <String, String>{};
  final Map<String, String> topSetters = <String, String>{};
  final Map<String, CallableApi> functions = <String, CallableApi>{};
  final Map<String, _RawClassDecl> classes = <String, _RawClassDecl>{};
  final Map<String, _RawMixinDecl> mixins = <String, _RawMixinDecl>{};
  final Map<String, ExtensionApi> extensions = <String, ExtensionApi>{};

  int i = 0;
  while (i < tokens.length) {
    i = _skipAnnotations(tokens, i);
    if (i >= tokens.length) {
      break;
    }

    final String word = tokens[i].text;
    if (tokens[i].kind == _TokenKind.ident && word == 'export') {
      final ({_ExportDirective? directive, int nextIndex}) parsedExp =
          _parseExportDirective(tokens, i);
      if (parsedExp.directive != null) {
        exports.add(parsedExp.directive!);
      }
      i = parsedExp.nextIndex;
      continue;
    }

    if (tokens[i].kind == _TokenKind.ident &&
        (word == 'import' || word == 'part' || word == 'library')) {
      i = _skipToSemicolon(tokens, i);
      continue;
    }

    final int declStart = i;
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

    // `enum Name ... { ... }`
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
          if (!enumName.startsWith('_')) {
            publicDeclared.add(enumName);
            enums[enumName] = _parseEnumConstants(tokens, i + 1, bodyEnd);
          }
          i = bodyEnd + 1;
          continue;
        }
      }
    }

    // `typedef ...;`
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'typedef') {
      final int semi = _skipToSemicolon(tokens, i) - 1;
      final ({String? name, String signature}) td = _parseTypedef(
        tokens,
        i + 1,
        semi,
      );
      if (td.name != null && !td.name!.startsWith('_')) {
        publicDeclared.add(td.name!);
        typedefs[td.name!] = td.signature;
      }
      i = semi + 1;
      continue;
    }

    // `class Name ... { ... }` or `class Name = Super with Mixin;`
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'class') {
      i++;
      if (i < tokens.length && tokens[i].kind == _TokenKind.ident) {
        final String className = tokens[i].text;
        i++;
        final ({List<String> typeParams, int nextIdx}) tp =
            _parseOptionalTypeParams(tokens, i);
        i = tp.nextIdx;
        final int headerStart = i;
        while (i < tokens.length &&
            tokens[i].text != '{' &&
            tokens[i].text != ';') {
          i++;
        }
        final ({
          String? superclass,
          List<String> mixins,
          List<String> interfaces,
          Set<String> allNames,
        })
        clauses = _parseClassHeaderClauses(tokens, headerStart, i);
        if (i < tokens.length && tokens[i].text == '{') {
          final int bodyEnd = _findMatchingBrace(tokens, i);
          final _RawClassDecl rawCls = _parseClassBody(
            tokens: tokens,
            bodyStart: i + 1,
            bodyEnd: bodyEnd,
            className: className,
            isSealed: modifiers.contains('sealed'),
            isAbstract: modifiers.contains('abstract'),
            isFinal: modifiers.contains('final'),
            isInterface: modifiers.contains('interface'),
            isBase: modifiers.contains('base'),
            isMixinClass: modifiers.contains('mixin'),
            typeParams: tp.typeParams,
            superclassClause: clauses.superclass,
            mixinClauses: clauses.mixins,
            interfaceClauses: clauses.interfaces,
            directSupertypeNames: clauses.allNames,
          );
          classes[className] = rawCls;
          if (!className.startsWith('_')) {
            publicDeclared.add(className);
          }
          i = bodyEnd + 1;
          continue;
        } else if (i < tokens.length && tokens[i].text == ';') {
          final _RawClassDecl rawAlias = _RawClassDecl(
            name: className,
            isSealed: modifiers.contains('sealed'),
            isAbstract: modifiers.contains('abstract'),
            isFinal: modifiers.contains('final'),
            isInterface: modifiers.contains('interface'),
            isBase: modifiers.contains('base'),
            isMixinClass: modifiers.contains('mixin'),
            typeParams: tp.typeParams,
            superclassClause: clauses.superclass,
            mixinClauses: clauses.mixins,
            interfaceClauses: clauses.interfaces,
            directSupertypeNames: clauses.allNames,
            constructors: const <String, _RawCtorDecl>{},
            allFieldTypes: const <String, String>{},
            getters: const <String, String>{},
            setters: const <String, String>{},
            staticGetters: const <String, String>{},
            staticSetters: const <String, String>{},
            methods: const <String, CallableApi>{},
            operators: const <String, CallableApi>{},
          );
          classes[className] = rawAlias;
          if (!className.startsWith('_')) {
            publicDeclared.add(className);
          }
          i++;
          continue;
        }
      }
    }

    // `mixin Name ... { ... }` (note: `'mixin'` was consumed into `modifiers`).
    if (modifiers.contains('mixin') &&
        i < tokens.length &&
        tokens[i].kind == _TokenKind.ident &&
        tokens[i].text != 'class') {
      final String mixinName = tokens[i].text;
      i++;
      final ({List<String> typeParams, int nextIdx}) tp =
          _parseOptionalTypeParams(tokens, i);
      i = tp.nextIdx;
      final int headerStart = i;
      while (i < tokens.length &&
          tokens[i].text != '{' &&
          tokens[i].text != ';') {
        i++;
      }
      final ({List<String> onClauses, List<String> interfaces}) mClauses =
          _parseMixinHeaderClauses(tokens, headerStart, i);
      if (i < tokens.length && tokens[i].text == '{') {
        final int bodyEnd = _findMatchingBrace(tokens, i);
        final _RawClassDecl parsedMembers = _parseClassBody(
          tokens: tokens,
          bodyStart: i + 1,
          bodyEnd: bodyEnd,
          className: mixinName,
          isSealed: false,
          isAbstract: true,
          isFinal: false,
          isInterface: false,
          isBase: modifiers.contains('base'),
          isMixinClass: true,
          typeParams: tp.typeParams,
          superclassClause: null,
          mixinClauses: const <String>[],
          interfaceClauses: mClauses.interfaces,
          directSupertypeNames: <String>{},
        );
        mixins[mixinName] = _RawMixinDecl(
          name: mixinName,
          isBase: modifiers.contains('base'),
          typeParams: tp.typeParams,
          onClauses: mClauses.onClauses,
          interfaceClauses: mClauses.interfaces,
          getters: parsedMembers.getters,
          setters: parsedMembers.setters,
          staticGetters: parsedMembers.staticGetters,
          staticSetters: parsedMembers.staticSetters,
          methods: parsedMembers.methods,
          operators: parsedMembers.operators,
        );
        if (!mixinName.startsWith('_')) {
          publicDeclared.add(mixinName);
        }
        i = bodyEnd + 1;
        continue;
      }
    }

    // `extension [Name]<T> on Type { ... }` (skip `extension type` if not used, or parse extension).
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'extension') {
      i++;
      if (i < tokens.length &&
          tokens[i].kind == _TokenKind.ident &&
          tokens[i].text == 'type') {
        // Skip extension type body if encountered.
        while (i < tokens.length &&
            tokens[i].text != '{' &&
            tokens[i].text != ';') {
          i++;
        }
        i = (i < tokens.length && tokens[i].text == '{')
            ? _findMatchingBrace(tokens, i) + 1
            : i + 1;
        continue;
      }

      String extName = '';
      if (i < tokens.length &&
          tokens[i].kind == _TokenKind.ident &&
          tokens[i].text != 'on') {
        extName = tokens[i].text;
        i++;
      }
      final ({List<String> typeParams, int nextIdx}) tp =
          _parseOptionalTypeParams(tokens, i);
      i = tp.nextIdx;
      String onType = '';
      if (i < tokens.length &&
          tokens[i].kind == _TokenKind.ident &&
          tokens[i].text == 'on') {
        i++;
        final int onStart = i;
        while (i < tokens.length && tokens[i].text != '{') {
          i++;
        }
        onType = _canonicalizeTypeTokens(tokens, onStart, i);
      } else {
        while (i < tokens.length && tokens[i].text != '{') {
          i++;
        }
      }
      if (i < tokens.length && tokens[i].text == '{') {
        final int bodyEnd = _findMatchingBrace(tokens, i);
        final String effectiveName = extName.isEmpty
            ? '<unnamed extension on $onType>'
            : extName;
        if (!extName.startsWith('_')) {
          final _RawClassDecl parsedMembers = _parseClassBody(
            tokens: tokens,
            bodyStart: i + 1,
            bodyEnd: bodyEnd,
            className: '__extension__',
            isSealed: false,
            isAbstract: true,
            isFinal: false,
            isInterface: false,
            isBase: false,
            isMixinClass: false,
            typeParams: tp.typeParams,
            superclassClause: null,
            mixinClauses: const <String>[],
            interfaceClauses: const <String>[],
            directSupertypeNames: const <String>{},
          );
          publicDeclared.add(effectiveName);
          extensions[effectiveName] = ExtensionApi(
            typeParams: tp.typeParams,
            onType: onType,
            getters: parsedMembers.getters,
            setters: parsedMembers.setters,
            staticGetters: parsedMembers.staticGetters,
            staticSetters: parsedMembers.staticSetters,
            methods: parsedMembers.methods,
            operators: parsedMembers.operators,
          );
        }
        i = bodyEnd + 1;
        continue;
      }
    }

    // Top-level function, getter, setter, or variable declaration (rewind to
    // `declStart` in case `final` was consumed into `modifiers`).
    i = _scanTopLevelDeclaration(
      tokens: tokens,
      start: declStart,
      publicDeclared: publicDeclared,
      topGetters: topGetters,
      topSetters: topSetters,
      functions: functions,
    );
  }

  return _ParsedFile(
    exports: exports,
    publicDeclaredNames: publicDeclared,
    enums: enums,
    typedefs: typedefs,
    topGetters: topGetters,
    topSetters: topSetters,
    functions: functions,
    classes: classes,
    mixins: mixins,
    extensions: extensions,
  );
}

({_ExportDirective? directive, int nextIndex}) _parseExportDirective(
  List<_Token> tokens,
  int exportIdx,
) {
  int i = exportIdx + 1;
  if (i >= tokens.length || tokens[i].kind != _TokenKind.string) {
    return (directive: null, nextIndex: _skipToSemicolon(tokens, i));
  }
  final String uri = _unquoteStringLiteral(tokens[i].text);
  i++;

  Set<String>? shown;
  Set<String>? hidden;

  while (i < tokens.length && tokens[i].text != ';') {
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'show') {
      shown ??= <String>{};
      i++;
      while (i < tokens.length &&
          tokens[i].text != ';' &&
          tokens[i].text != 'hide' &&
          tokens[i].text != 'show') {
        if (tokens[i].kind == _TokenKind.ident) {
          shown.add(tokens[i].text);
        }
        i++;
      }
      continue;
    }
    if (tokens[i].kind == _TokenKind.ident && tokens[i].text == 'hide') {
      hidden ??= <String>{};
      i++;
      while (i < tokens.length &&
          tokens[i].text != ';' &&
          tokens[i].text != 'show' &&
          tokens[i].text != 'hide') {
        if (tokens[i].kind == _TokenKind.ident) {
          hidden.add(tokens[i].text);
        }
        i++;
      }
      continue;
    }
    i++;
  }
  if (i < tokens.length && tokens[i].text == ';') {
    i++;
  }
  return (
    directive: _ExportDirective(uri: uri, shown: shown, hidden: hidden),
    nextIndex: i,
  );
}

({String? name, String signature}) _parseTypedef(
  List<_Token> tokens,
  int start,
  int end,
) {
  int eqIdx = -1;
  int angleDepth = 0;
  int parenDepth = 0;
  for (int k = start; k < end; k++) {
    final String t = tokens[k].text;
    if (t == '<') {
      angleDepth++;
    } else if (t == '>' && angleDepth > 0) {
      angleDepth--;
    } else if (t == '(') {
      parenDepth++;
    } else if (t == ')' && parenDepth > 0) {
      parenDepth--;
    } else if (angleDepth == 0 && parenDepth == 0 && t == '=') {
      eqIdx = k;
      break;
    }
  }

  // Modern `typedef Name<T> = RHS;`
  if (eqIdx != -1) {
    if (start >= eqIdx || tokens[start].kind != _TokenKind.ident) {
      return (name: null, signature: '');
    }
    final String name = tokens[start].text;
    final ({List<String> typeParams, int nextIdx}) tp =
        _parseOptionalTypeParams(tokens, start + 1, limit: eqIdx);
    final String rhs = _canonicalizeTypeTokens(tokens, eqIdx + 1, end);
    final String tpPrefix = tp.typeParams.isNotEmpty
        ? '<${tp.typeParams.join(', ')}> '
        : '';
    return (name: name, signature: '$tpPrefix= $rhs');
  }

  // Legacy `typedef ReturnType Name<T>(Params);`
  int openParen = -1;
  int closeParen = -1;
  int pDepth = 0;
  for (int k = start; k < end; k++) {
    if (tokens[k].text == '(') {
      if (pDepth == 0) {
        openParen = k;
      }
      pDepth++;
    } else if (tokens[k].text == ')' && pDepth > 0) {
      pDepth--;
      if (pDepth == 0) {
        closeParen = k;
      }
    }
  }
  if (openParen == -1 || closeParen == -1) {
    return (name: null, signature: '');
  }
  final ({String? ident, int identIdx, List<String> typeParams}) header =
      _identAndTypeParamsBeforeParen(tokens, start, openParen);
  if (header.ident == null) {
    return (name: null, signature: '');
  }
  final String retType = header.identIdx > start
      ? _canonicalizeTypeTokens(tokens, start, header.identIdx)
      : 'dynamic';
  final String fnType = _canonicalizeFunctionSignatureFromParen(
    retType,
    const <String>[],
    tokens,
    openParen,
    closeParen,
  );
  final String tpPrefix = header.typeParams.isNotEmpty
      ? '<${header.typeParams.join(', ')}> '
      : '';
  return (name: header.ident, signature: '$tpPrefix= $fnType');
}

int _scanTopLevelDeclaration({
  required List<_Token> tokens,
  required int start,
  required Set<String> publicDeclared,
  required Map<String, String> topGetters,
  required Map<String, String> topSetters,
  required Map<String, CallableApi> functions,
}) {
  int i = start;
  final Set<String> mods = <String>{};
  while (i < tokens.length &&
      tokens[i].kind == _TokenKind.ident &&
      (tokens[i].text == 'const' ||
          tokens[i].text == 'final' ||
          tokens[i].text == 'late' ||
          tokens[i].text == 'external')) {
    mods.add(tokens[i].text);
    i++;
  }
  final int memberStart = i;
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
      if (t == '=' ||
          t == ';' ||
          t == '{' ||
          tokens[i].kind == _TokenKind.arrow) {
        break;
      }
    }
    i++;
  }

  if (i >= tokens.length) {
    return tokens.length;
  }

  final String delim = tokens[i].text;

  // Top-level getter: `Type get name => ...` or `Type get name { ... }`.
  if (delim != '=' &&
      i - 2 >= memberStart &&
      tokens[i - 2].kind == _TokenKind.ident &&
      tokens[i - 2].text == 'get' &&
      tokens[i - 1].kind == _TokenKind.ident) {
    final String name = tokens[i - 1].text;
    if (!name.startsWith('_')) {
      final String type = (i - 2 > memberStart)
          ? _canonicalizeTypeTokens(tokens, memberStart, i - 2)
          : 'dynamic';
      publicDeclared.add(name);
      topGetters[name] = type;
    }
    return _skipMemberBody(tokens, i, tokens.length);
  }

  // Top-level setter: `set name(Type v) { ... }`.
  if (delim != '=' &&
      lastCloseParen != -1 &&
      openParenForLastClose - 2 >= memberStart &&
      tokens[openParenForLastClose - 2].kind == _TokenKind.ident &&
      tokens[openParenForLastClose - 2].text == 'set' &&
      tokens[openParenForLastClose - 1].kind == _TokenKind.ident) {
    final String name = tokens[openParenForLastClose - 1].text;
    if (!name.startsWith('_')) {
      final _RawCtorDecl parsed = _parseParamList(
        tokens,
        openParenForLastClose,
        lastCloseParen,
      );
      final String vType = parsed.api.positionalTypes.isNotEmpty
          ? parsed.api.positionalTypes.first
          : 'dynamic';
      publicDeclared.add(name);
      topSetters[name] = vType;
    }
    return _skipMemberBody(tokens, i, tokens.length);
  }

  // Top-level function.
  int beforeDelim = i - 1;
  while (beforeDelim >= memberStart &&
      (tokens[beforeDelim].text == '*' ||
          tokens[beforeDelim].text == 'async' ||
          tokens[beforeDelim].text == 'sync')) {
    beforeDelim--;
  }
  if (delim != '=' && beforeDelim == lastCloseParen && lastCloseParen != -1) {
    final ({String? ident, int identIdx, List<String> typeParams}) header =
        _identAndTypeParamsBeforeParen(
          tokens,
          memberStart,
          openParenForLastClose,
        );
    if (header.ident != null && !header.ident!.startsWith('_')) {
      final String retType = header.identIdx > memberStart
          ? _canonicalizeTypeTokens(tokens, memberStart, header.identIdx)
          : 'dynamic';
      final _RawCtorDecl parsed = _parseParamList(
        tokens,
        openParenForLastClose,
        lastCloseParen,
      );
      publicDeclared.add(header.ident!);
      functions[header.ident!] = parsed.api.copyWith(
        returnType: retType,
        typeParams: header.typeParams,
      );
    }
    return _skipMemberBody(tokens, i, tokens.length);
  }

  // Top-level variable/constant declaration(s).
  final int semiIdx = _findFieldSemicolon(tokens, memberStart, tokens.length);
  final List<({String name, String type})> fields = _extractTypedFields(
    tokens,
    memberStart,
    semiIdx,
  );
  final bool isImmutable = mods.contains('final') || mods.contains('const');
  for (final ({String name, String type}) f in fields) {
    if (f.name.startsWith('_')) {
      continue;
    }
    publicDeclared.add(f.name);
    topGetters[f.name] = f.type;
    if (!isImmutable) {
      topSetters[f.name] = f.type;
    }
  }
  return semiIdx < tokens.length ? semiIdx + 1 : tokens.length;
}

({
  String? superclass,
  List<String> mixins,
  List<String> interfaces,
  Set<String> allNames,
})
_parseClassHeaderClauses(List<_Token> tokens, int start, int end) {
  String? superclass;
  final List<String> mixins = <String>[];
  final List<String> interfaces = <String>[];
  final Set<String> allNames = <String>{};

  // Handle mixin application class: `class Foo = Super with Mix1, Mix2 implements Bar;`
  int i = start;
  if (i < end && tokens[i].text == '=') {
    i++;
    final int supStart = i;
    int aDepth = 0;
    while (i < end) {
      final String t = tokens[i].text;
      if (t == '<') {
        aDepth++;
      } else if (t == '>' && aDepth > 0) {
        aDepth--;
      } else if (aDepth == 0 &&
          tokens[i].kind == _TokenKind.ident &&
          (t == 'with' || t == 'implements')) {
        break;
      }
      i++;
    }
    superclass = _canonicalizeTypeTokens(tokens, supStart, i);
    if (superclass.isNotEmpty) {
      allNames.add(_stripTypeArgs(superclass));
    }
  }

  String mode = '';
  int clauseItemStart = -1;
  int aDepth = 0;

  void flushItem(int itemEnd) {
    if (clauseItemStart == -1 || itemEnd <= clauseItemStart) {
      return;
    }
    final String typeStr = _canonicalizeTypeTokens(
      tokens,
      clauseItemStart,
      itemEnd,
    );
    if (typeStr.isEmpty) {
      return;
    }
    allNames.add(_stripTypeArgs(typeStr));
    if (mode == 'extends') {
      superclass = typeStr;
    } else if (mode == 'with') {
      mixins.add(typeStr);
    } else if (mode == 'implements') {
      interfaces.add(typeStr);
    }
  }

  while (i < end) {
    final String t = tokens[i].text;
    if (t == '<') {
      aDepth++;
      i++;
      continue;
    }
    if (t == '>' && aDepth > 0) {
      aDepth--;
      i++;
      continue;
    }
    if (aDepth == 0 &&
        tokens[i].kind == _TokenKind.ident &&
        (t == 'extends' || t == 'with' || t == 'implements')) {
      flushItem(i);
      mode = t;
      clauseItemStart = i + 1;
      i++;
      continue;
    }
    if (aDepth == 0 && t == ',' && mode.isNotEmpty) {
      flushItem(i);
      clauseItemStart = i + 1;
      i++;
      continue;
    }
    i++;
  }
  flushItem(end);

  return (
    superclass: superclass,
    mixins: mixins,
    interfaces: interfaces,
    allNames: allNames,
  );
}

({List<String> onClauses, List<String> interfaces}) _parseMixinHeaderClauses(
  List<_Token> tokens,
  int start,
  int end,
) {
  final List<String> onClauses = <String>[];
  final List<String> interfaces = <String>[];
  String mode = '';
  int itemStart = -1;
  int aDepth = 0;

  void flush(int itemEnd) {
    if (itemStart == -1 || itemEnd <= itemStart) {
      return;
    }
    final String typeStr = _canonicalizeTypeTokens(tokens, itemStart, itemEnd);
    if (typeStr.isEmpty) {
      return;
    }
    if (mode == 'on') {
      onClauses.add(typeStr);
    } else if (mode == 'implements') {
      interfaces.add(typeStr);
    }
  }

  for (int i = start; i < end; i++) {
    final String t = tokens[i].text;
    if (t == '<') {
      aDepth++;
      continue;
    }
    if (t == '>' && aDepth > 0) {
      aDepth--;
      continue;
    }
    if (aDepth == 0 &&
        tokens[i].kind == _TokenKind.ident &&
        (t == 'on' || t == 'implements')) {
      flush(i);
      mode = t;
      itemStart = i + 1;
      continue;
    }
    if (aDepth == 0 && t == ',' && mode.isNotEmpty) {
      flush(i);
      itemStart = i + 1;
      continue;
    }
  }
  flush(end);
  return (onClauses: onClauses, interfaces: interfaces);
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

_RawClassDecl _parseClassBody({
  required List<_Token> tokens,
  required int bodyStart,
  required int bodyEnd,
  required String className,
  required bool isSealed,
  required bool isAbstract,
  required bool isFinal,
  required bool isInterface,
  required bool isBase,
  required bool isMixinClass,
  required List<String> typeParams,
  required String? superclassClause,
  required List<String> mixinClauses,
  required List<String> interfaceClauses,
  required Set<String> directSupertypeNames,
}) {
  final Map<String, _RawCtorDecl> constructors = <String, _RawCtorDecl>{};
  final Map<String, String> allFieldTypes = <String, String>{};
  final Map<String, String> getters = <String, String>{};
  final Map<String, String> setters = <String, String>{};
  final Map<String, String> staticGetters = <String, String>{};
  final Map<String, String> staticSetters = <String, String>{};
  final Map<String, CallableApi> methods = <String, CallableApi>{};
  final Map<String, CallableApi> operators = <String, CallableApi>{};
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
    final bool isFieldFinal = mods.contains('final');
    final bool isConst = mods.contains('const');
    final bool isFactory = mods.contains('factory');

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
      if (ctorName == 'new') {
        ctorName = '';
      }
      final int pEnd = _findMatchingParen(tokens, pStart);
      final _RawCtorDecl rawSig = _parseParamList(
        tokens,
        pStart,
        pEnd,
        isConst: isConst,
        isFactory: isFactory,
      );
      i = _skipConstructorTail(tokens, pEnd + 1, bodyEnd);
      if (!ctorName.startsWith('_')) {
        constructors[ctorName] = rawSig;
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

    // 2. Operator: `RetType operator <op>(...)`
    if (operatorIdx != -1 && openParenForLastClose > operatorIdx) {
      final StringBuffer opBuf = StringBuffer();
      for (int k = operatorIdx + 1; k < openParenForLastClose; k++) {
        opBuf.write(tokens[k].text);
      }
      final String opName = opBuf.toString();
      if (opName != '==') {
        final String retType = operatorIdx > memberStart
            ? _canonicalizeTypeTokens(tokens, memberStart, operatorIdx)
            : 'dynamic';
        final _RawCtorDecl parsed = _parseParamList(
          tokens,
          openParenForLastClose,
          lastCloseParen,
        );
        operators[opName] = parsed.api.copyWith(returnType: retType);
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 3. Getter: `RetType get <name>` followed directly by `{`, `=>`, or `;`.
    if (delim != '=' &&
        i - 2 >= memberStart &&
        tokens[i - 2].kind == _TokenKind.ident &&
        tokens[i - 2].text == 'get' &&
        tokens[i - 1].kind == _TokenKind.ident) {
      final String getterName = tokens[i - 1].text;
      if (!getterName.startsWith('_') &&
          getterName != 'hashCode' &&
          getterName != 'runtimeType') {
        final String retType = (i - 2 > memberStart)
            ? _canonicalizeTypeTokens(tokens, memberStart, i - 2)
            : 'dynamic';
        (isStatic ? staticGetters : getters)[getterName] = retType;
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 4. Setter: `[void] set <name>(Type v)`
    if (delim != '=' &&
        lastCloseParen != -1 &&
        openParenForLastClose - 2 >= memberStart &&
        tokens[openParenForLastClose - 2].kind == _TokenKind.ident &&
        tokens[openParenForLastClose - 2].text == 'set' &&
        tokens[openParenForLastClose - 1].kind == _TokenKind.ident) {
      final String setterName = tokens[openParenForLastClose - 1].text;
      if (!setterName.startsWith('_')) {
        final _RawCtorDecl parsed = _parseParamList(
          tokens,
          openParenForLastClose,
          lastCloseParen,
        );
        final String valType = parsed.api.positionalTypes.isNotEmpty
            ? parsed.api.positionalTypes.first
            : 'dynamic';
        (isStatic ? staticSetters : setters)[setterName] = valType;
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 5. Method.
    int beforeDelim = i - 1;
    while (beforeDelim >= memberStart &&
        (tokens[beforeDelim].text == '*' ||
            tokens[beforeDelim].text == 'async' ||
            tokens[beforeDelim].text == 'sync')) {
      beforeDelim--;
    }
    if (delim != '=' && beforeDelim == lastCloseParen && lastCloseParen != -1) {
      final ({String? ident, int identIdx, List<String> typeParams}) header =
          _identAndTypeParamsBeforeParen(
            tokens,
            memberStart,
            openParenForLastClose,
          );
      final String? methodName = header.ident;
      if (methodName != null &&
          !methodName.startsWith('_') &&
          methodName != 'toString' &&
          methodName != 'noSuchMethod') {
        final String retType = header.identIdx > memberStart
            ? _canonicalizeTypeTokens(tokens, memberStart, header.identIdx)
            : 'dynamic';
        final _RawCtorDecl parsed = _parseParamList(
          tokens,
          openParenForLastClose,
          lastCloseParen,
        );
        methods[methodName] = parsed.api.copyWith(
          returnType: retType,
          typeParams: header.typeParams,
          isStatic: isStatic,
        );
      }
      i = _skipMemberBody(tokens, i, bodyEnd);
      continue;
    }

    // 6. Field declaration(s) ending at `;`.
    final int semiIdx = _findFieldSemicolon(tokens, memberStart, bodyEnd);
    final List<({String name, String type})> fields = _extractTypedFields(
      tokens,
      memberStart,
      semiIdx,
    );
    for (final ({String name, String type}) field in fields) {
      if (!isStatic) {
        allFieldTypes[field.name] = field.type;
      }
      if (field.name.startsWith('_')) {
        continue;
      }
      (isStatic ? staticGetters : getters)[field.name] = field.type;
      if (!isFieldFinal && !isConst) {
        (isStatic ? staticSetters : setters)[field.name] = field.type;
      }
    }
    i = semiIdx + 1;
  }

  if (!sawAnyConstructor &&
      !isAbstract &&
      !isSealed &&
      className != '__extension__') {
    constructors[''] = const _RawCtorDecl(
      api: CallableApi(
        minPos: 0,
        maxPos: 0,
        positionalTypes: <String>[],
        named: <String, NamedParamApi>{},
      ),
      unresolvedThisPos: <int, String>{},
      unresolvedSuperPos: <int, String>{},
      unresolvedThisNamed: <String>{},
      unresolvedSuperNamed: <String>{},
    );
  }

  return _RawClassDecl(
    name: className,
    isSealed: isSealed,
    isAbstract: isAbstract,
    isFinal: isFinal,
    isInterface: isInterface,
    isBase: isBase,
    isMixinClass: isMixinClass,
    typeParams: typeParams,
    superclassClause: superclassClause,
    mixinClauses: mixinClauses,
    interfaceClauses: interfaceClauses,
    directSupertypeNames: directSupertypeNames,
    constructors: constructors,
    allFieldTypes: allFieldTypes,
    getters: getters,
    setters: setters,
    staticGetters: staticGetters,
    staticSetters: staticSetters,
    methods: methods,
    operators: operators,
  );
}

({List<String> typeParams, int nextIdx}) _parseOptionalTypeParams(
  List<_Token> tokens,
  int start, {
  int? limit,
}) {
  final int end = limit ?? tokens.length;
  if (start >= end || tokens[start].text != '<') {
    return (typeParams: const <String>[], nextIdx: start);
  }
  int aDepth = 1;
  int i = start + 1;
  int itemStart = i;
  final List<String> params = <String>[];

  while (i < end && aDepth > 0) {
    final String t = tokens[i].text;
    if (t == '<') {
      aDepth++;
    } else if (t == '>') {
      aDepth--;
      if (aDepth == 0) {
        final String p = _canonicalizeTypeTokens(tokens, itemStart, i);
        if (p.isNotEmpty) {
          params.add(p);
        }
        return (typeParams: params, nextIdx: i + 1);
      }
    } else if (aDepth == 1 && t == ',') {
      final String p = _canonicalizeTypeTokens(tokens, itemStart, i);
      if (p.isNotEmpty) {
        params.add(p);
      }
      itemStart = i + 1;
    }
    i++;
  }
  return (typeParams: params, nextIdx: i);
}

({String? ident, int identIdx, List<String> typeParams})
_identAndTypeParamsBeforeParen(List<_Token> tokens, int start, int openParen) {
  int k = openParen - 1;
  List<String> typeParams = const <String>[];
  if (k >= start && tokens[k].text == '>') {
    int angleDepth = 1;
    final int closeAngle = k;
    k--;
    while (k >= start && angleDepth > 0) {
      if (tokens[k].text == '>') {
        angleDepth++;
      } else if (tokens[k].text == '<') {
        angleDepth--;
      }
      k--;
    }
    final int openAngle = k + 1;
    typeParams = _parseOptionalTypeParams(
      tokens,
      openAngle,
      limit: closeAngle + 1,
    ).typeParams;
  }
  if (k >= start && tokens[k].kind == _TokenKind.ident) {
    return (ident: tokens[k].text, identIdx: k, typeParams: typeParams);
  }
  return (ident: null, identIdx: -1, typeParams: const <String>[]);
}

_RawCtorDecl _parseParamList(
  List<_Token> tokens,
  int openParen,
  int closeParen, {
  bool isConst = false,
  bool isFactory = false,
}) {
  int minPos = 0;
  int maxPos = 0;
  final List<String> positionalTypes = <String>[];
  final Map<String, NamedParamApi> named = <String, NamedParamApi>{};
  final Map<int, String> unresolvedThisPos = <int, String>{};
  final Map<int, String> unresolvedSuperPos = <int, String>{};
  final Set<String> unresolvedThisNamed = <String>{};
  final Set<String> unresolvedSuperNamed = <String>{};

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
        if ((pt == '=' || pt == ':') && eqIdx == -1) {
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

    final _ParsedSingleParam parsed = _parseSingleParamDecl(
      tokens,
      paramStart,
      declEnd,
    );

    if (inNamed) {
      if (parsed.name != null) {
        named[parsed.name!] = NamedParamApi(
          isRequired: parsed.isRequired,
          type: parsed.type,
        );
        if (parsed.type.isEmpty && parsed.isThisField) {
          unresolvedThisNamed.add(parsed.name!);
        } else if (parsed.type.isEmpty && parsed.isSuperField) {
          unresolvedSuperNamed.add(parsed.name!);
        }
      }
    } else {
      final int posIdx = maxPos;
      if (!inOptionalPositional) {
        minPos++;
      }
      maxPos++;
      positionalTypes.add(parsed.type);
      if (parsed.type.isEmpty && parsed.name != null) {
        if (parsed.isThisField) {
          unresolvedThisPos[posIdx] = parsed.name!;
        } else if (parsed.isSuperField) {
          unresolvedSuperPos[posIdx] = parsed.name!;
        }
      }
    }
  }

  return _RawCtorDecl(
    api: CallableApi(
      minPos: minPos,
      maxPos: maxPos,
      positionalTypes: positionalTypes,
      named: named,
      isConst: isConst,
      isFactory: isFactory,
    ),
    unresolvedThisPos: unresolvedThisPos,
    unresolvedSuperPos: unresolvedSuperPos,
    unresolvedThisNamed: unresolvedThisNamed,
    unresolvedSuperNamed: unresolvedSuperNamed,
  );
}

final class _ParsedSingleParam {
  const _ParsedSingleParam({
    required this.name,
    required this.type,
    required this.isRequired,
    required this.isThisField,
    required this.isSuperField,
  });

  final String? name;
  final String type;
  final bool isRequired;
  final bool isThisField;
  final bool isSuperField;
}

_ParsedSingleParam _parseSingleParamDecl(
  List<_Token> tokens,
  int start,
  int end,
) {
  int k = start;
  bool isRequired = false;
  while (k < end &&
      tokens[k].kind == _TokenKind.ident &&
      (tokens[k].text == 'required' ||
          tokens[k].text == 'covariant' ||
          tokens[k].text == 'final')) {
    if (tokens[k].text == 'required') {
      isRequired = true;
    }
    k++;
  }
  if (k >= end) {
    return _ParsedSingleParam(
      name: null,
      type: 'dynamic',
      isRequired: isRequired,
      isThisField: false,
      isSuperField: false,
    );
  }

  // Legacy function-typed parameter: `[RetType] name<T>(Params)[?]`
  int closeParen = -1;
  bool nullableFnParam = false;
  if (tokens[end - 1].text == ')') {
    closeParen = end - 1;
  } else if (end - 2 >= k &&
      tokens[end - 1].text == '?' &&
      tokens[end - 2].text == ')') {
    closeParen = end - 2;
    nullableFnParam = true;
  }
  if (closeParen != -1) {
    int pDepth = 1;
    int openParen = closeParen - 1;
    while (openParen >= k && pDepth > 0) {
      if (tokens[openParen].text == ')') {
        pDepth++;
      } else if (tokens[openParen].text == '(') {
        pDepth--;
      }
      openParen--;
    }
    openParen++;
    // Distinguish `void Function(int) cb` (handled below because `cb` is at `end - 1`)
    // from `void cb(int x)` (where `)` is at `closeParen`). Notice if token before
    // `openParen` (ignoring `<...>`) is `Function`, this is an anonymous parameter
    // inside `Function(...)`, NOT a named parameter!
    final ({String? ident, int identIdx, List<String> typeParams}) fnHead =
        _identAndTypeParamsBeforeParen(tokens, k, openParen);
    if (fnHead.ident != null && fnHead.ident != 'Function') {
      bool isThis = false;
      bool isSuper = false;
      int retEnd = fnHead.identIdx;
      if (retEnd - 2 >= k &&
          tokens[retEnd - 1].text == '.' &&
          (tokens[retEnd - 2].text == 'this' ||
              tokens[retEnd - 2].text == 'super')) {
        isThis = tokens[retEnd - 2].text == 'this';
        isSuper = tokens[retEnd - 2].text == 'super';
        retEnd -= 2;
      }
      final String retType = retEnd > k
          ? _canonicalizeTypeTokens(tokens, k, retEnd)
          : (isThis || isSuper ? '' : 'dynamic');
      if (retType.isEmpty && (isThis || isSuper)) {
        return _ParsedSingleParam(
          name: fnHead.ident,
          type: '',
          isRequired: isRequired,
          isThisField: isThis,
          isSuperField: isSuper,
        );
      }
      final String fnSig = _canonicalizeFunctionSignatureFromParen(
        retType,
        fnHead.typeParams,
        tokens,
        openParen,
        closeParen,
      );
      return _ParsedSingleParam(
        name: fnHead.ident,
        type: nullableFnParam ? '$fnSig?' : fnSig,
        isRequired: isRequired,
        isThisField: isThis,
        isSuperField: isSuper,
      );
    }
  }

  // Standard `[Type] [this.|super.]name`
  if (tokens[end - 1].kind == _TokenKind.ident &&
      tokens[end - 1].text != 'Function') {
    final String paramName = tokens[end - 1].text;
    int typeEnd = end - 1;
    bool isThis = false;
    bool isSuper = false;
    if (typeEnd - 2 >= k &&
        tokens[typeEnd - 1].text == '.' &&
        (tokens[typeEnd - 2].text == 'this' ||
            tokens[typeEnd - 2].text == 'super')) {
      isThis = tokens[typeEnd - 2].text == 'this';
      isSuper = tokens[typeEnd - 2].text == 'super';
      typeEnd -= 2;
    }
    if (typeEnd == k) {
      if (isThis || isSuper) {
        return _ParsedSingleParam(
          name: paramName,
          type: '',
          isRequired: isRequired,
          isThisField: isThis,
          isSuperField: isSuper,
        );
      }
      // Single bare identifier in a `Function(Type)` list is a type, whereas in
      // a normal method `(x)` without type is `dynamic`.
      return _ParsedSingleParam(
        name: paramName,
        type: 'dynamic',
        isRequired: isRequired,
        isThisField: false,
        isSuperField: false,
      );
    }
    final String explicitType = _canonicalizeTypeTokens(tokens, k, typeEnd);
    return _ParsedSingleParam(
      name: paramName,
      type: explicitType,
      isRequired: isRequired,
      isThisField: isThis,
      isSuperField: isSuper,
    );
  }

  return _ParsedSingleParam(
    name: null,
    type: _canonicalizeTypeTokens(tokens, k, end),
    isRequired: isRequired,
    isThisField: false,
    isSuperField: false,
  );
}

List<({String name, String type})> _extractTypedFields(
  List<_Token> tokens,
  int start,
  int semiIdx,
) {
  final List<({String name, String type})> result =
      <({String name, String type})>[];
  int k = start;
  while (k < semiIdx &&
      tokens[k].kind == _TokenKind.ident &&
      (tokens[k].text == 'var' ||
          tokens[k].text == 'final' ||
          tokens[k].text == 'const' ||
          tokens[k].text == 'late')) {
    k++;
  }
  if (k >= semiIdx) {
    return result;
  }

  // Locate first field name: the identifier immediately preceding the first
  // top-level `=`, `,`, or `;`.
  int pDepth = 0;
  int bDepth = 0;
  int sDepth = 0;
  int aDepth = 0;
  int firstDelim = semiIdx;
  for (int i = k; i < semiIdx; i++) {
    final String t = tokens[i].text;
    final bool top = pDepth == 0 && bDepth == 0 && sDepth == 0 && aDepth == 0;
    if (top && (t == '=' || t == ',')) {
      firstDelim = i;
      break;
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
    } else if (pDepth == 0 && bDepth == 0 && sDepth == 0) {
      if (t == '<') {
        aDepth++;
      } else if (t == '>' && aDepth > 0) {
        aDepth--;
      }
    }
  }

  if (firstDelim <= k || tokens[firstDelim - 1].kind != _TokenKind.ident) {
    return result;
  }
  final int firstNameIdx = firstDelim - 1;
  final String sharedType = firstNameIdx > k
      ? _canonicalizeTypeTokens(tokens, k, firstNameIdx)
      : 'dynamic';

  // Extract all comma-separated variable names in this field declaration.
  pDepth = 0;
  bDepth = 0;
  sDepth = 0;
  aDepth = 0;
  bool inInit = false;
  int segStart = firstNameIdx;

  for (int i = firstNameIdx; i <= semiIdx && i < tokens.length; i++) {
    final String t = i == semiIdx ? ';' : tokens[i].text;
    final bool top = pDepth == 0 && bDepth == 0 && sDepth == 0 && aDepth == 0;
    if (top && !inInit && t == '=') {
      for (int m = i - 1; m >= segStart; m--) {
        if (tokens[m].kind == _TokenKind.ident) {
          result.add((name: tokens[m].text, type: sharedType));
          break;
        }
      }
      inInit = true;
      continue;
    }
    if (top && (t == ',' || t == ';')) {
      if (!inInit) {
        for (int m = i - 1; m >= segStart; m--) {
          if (tokens[m].kind == _TokenKind.ident) {
            result.add((name: tokens[m].text, type: sharedType));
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
    } else if (pDepth == 0 && bDepth == 0 && sDepth == 0) {
      if (!inInit) {
        if (t == '<') {
          aDepth++;
        } else if (t == '>' && aDepth > 0) {
          aDepth--;
        }
      } else if (t == '<') {
        final int matchedGt = _tryMatchTypeArguments(tokens, i, semiIdx);
        if (matchedGt != -1) {
          i = matchedGt;
        }
      }
    }
  }
  return result;
}

/// Attempts to match a `<...>` type argument list starting at [ltIdx] before
/// [limit]. Returns the index of the closing `>` token when every top-level
/// token inside `<...>` is a valid Dart type-argument token, or `-1` when `<`
/// is a relational comparison operator in an initializer expression.
int _tryMatchTypeArguments(List<_Token> tokens, int ltIdx, int limit) {
  int angle = 1;
  int p = 0;
  int b = 0;
  int s = 0;
  for (int i = ltIdx + 1; i < limit && i < tokens.length; i++) {
    final _Token tok = tokens[i];
    final String t = tok.text;
    if (p == 0 && b == 0 && s == 0) {
      if (t == '<') {
        angle++;
        continue;
      }
      if (t == '>') {
        angle--;
        if (angle == 0) {
          return i;
        }
        continue;
      }
      if (tok.kind == _TokenKind.ident ||
          t == ',' ||
          t == '.' ||
          t == '?' ||
          t == '(' ||
          t == '{') {
        if (t == '(') {
          p++;
        } else if (t == '{') {
          b++;
        }
        continue;
      }
      return -1;
    }
    if (t == '(') {
      p++;
    } else if (t == ')' && p > 0) {
      p--;
    } else if (t == '{') {
      b++;
    } else if (t == '}' && b > 0) {
      b--;
    } else if (t == '[') {
      s++;
    } else if (t == ']' && s > 0) {
      s--;
    }
  }
  return -1;
}

/// Canonicalizes a slice of Dart type tokens (`[start, end)`), stripping
/// positional parameter names inside `Function(...)` types so cosmetic parameter
/// renames inside function types do not cause false positives while every
/// return, positional, and named parameter type is preserved verbatim.
String _canonicalizeTypeTokens(List<_Token> tokens, int start, int end) {
  if (end <= start) {
    return '';
  }

  // Detect top-level `... Function [<T>] ( ... ) [?]` so positional parameter
  // names inside `Function(...)` are canonicalized cleanly.
  int pDepth = 0;
  int aDepth = 0;
  int bDepth = 0;
  int fnIdx = -1;
  for (int i = start; i < end; i++) {
    final String t = tokens[i].text;
    if (t == '(') {
      pDepth++;
    } else if (t == ')' && pDepth > 0) {
      pDepth--;
    } else if (t == '{') {
      bDepth++;
    } else if (t == '}' && bDepth > 0) {
      bDepth--;
    } else if (pDepth == 0 && bDepth == 0 && t == '<') {
      aDepth++;
    } else if (pDepth == 0 && bDepth == 0 && t == '>' && aDepth > 0) {
      aDepth--;
    } else if (pDepth == 0 &&
        bDepth == 0 &&
        aDepth == 0 &&
        tokens[i].kind == _TokenKind.ident &&
        t == 'Function') {
      fnIdx = i;
    }
  }

  if (fnIdx != -1) {
    final ({List<String> typeParams, int nextIdx}) tp =
        _parseOptionalTypeParams(tokens, fnIdx + 1, limit: end);
    if (tp.nextIdx < end && tokens[tp.nextIdx].text == '(') {
      final int closeParen = _findMatchingParen(tokens, tp.nextIdx);
      if (closeParen < end &&
          (closeParen == end - 1 ||
              (closeParen == end - 2 && tokens[end - 1].text == '?'))) {
        final String ret = fnIdx > start
            ? _canonicalizeTypeTokens(tokens, start, fnIdx)
            : 'dynamic';
        final String sig = _canonicalizeFunctionSignatureFromParen(
          ret,
          tp.typeParams,
          tokens,
          tp.nextIdx,
          closeParen,
        );
        final bool nullable =
            closeParen == end - 2 && tokens[end - 1].text == '?';
        return nullable ? '$sig?' : sig;
      }
    }
  }

  final StringBuffer out = StringBuffer();
  for (int i = start; i < end; i++) {
    final String cur = tokens[i].text;
    if (i > start) {
      final String prev = tokens[i - 1].text;
      if (_needsSpaceBetweenTypeTokens(prev, cur)) {
        out.write(' ');
      }
    }
    out.write(cur);
  }
  return out.toString();
}

String _canonicalizeFunctionSignatureFromParen(
  String returnType,
  List<String> typeParams,
  List<_Token> tokens,
  int openParen,
  int closeParen,
) {
  final List<String> reqPos = <String>[];
  final List<String> optPos = <String>[];
  final Map<String, String> named = <String, String>{};

  int i = openParen + 1;
  bool inOpt = false;
  bool inNamed = false;

  while (i < closeParen) {
    final String t = tokens[i].text;
    if (!inOpt && !inNamed && t == '[') {
      inOpt = true;
      i++;
      continue;
    }
    if (!inOpt && !inNamed && t == '{') {
      inNamed = true;
      i++;
      continue;
    }
    if ((inOpt && t == ']') || (inNamed && t == '}')) {
      inOpt = false;
      inNamed = false;
      i++;
      continue;
    }
    if (t == ',') {
      i++;
      continue;
    }
    i = _skipAnnotations(tokens, i, limit: closeParen);
    if (i >= closeParen ||
        tokens[i].text == ']' ||
        tokens[i].text == '}' ||
        tokens[i].text == ',') {
      continue;
    }

    final int pStart = i;
    int pD = 0;
    int bD = 0;
    int sD = 0;
    int aD = 0;
    while (i < closeParen) {
      final String pt = tokens[i].text;
      if (pD == 0 && bD == 0 && sD == 0 && aD == 0) {
        if (pt == ',' || (inOpt && pt == ']') || (inNamed && pt == '}')) {
          break;
        }
      }
      if (pt == '(') {
        pD++;
      } else if (pt == ')' && pD > 0) {
        pD--;
      } else if (pt == '{') {
        bD++;
      } else if (pt == '}' && bD > 0) {
        bD--;
      } else if (pt == '[') {
        sD++;
      } else if (pt == ']' && sD > 0) {
        sD--;
      } else if (pt == '<') {
        aD++;
      } else if (pt == '>' && aD > 0) {
        aD--;
      }
      i++;
    }
    final int pEnd = i;

    if (inNamed) {
      final _ParsedSingleParam p = _parseSingleParamDecl(tokens, pStart, pEnd);
      if (p.name != null) {
        final String reqPrefix = p.isRequired ? 'required ' : '';
        named[p.name!] = '$reqPrefix${p.type} ${p.name}';
      }
    } else {
      final String posType = _extractFunctionTypePositionalType(
        tokens,
        pStart,
        pEnd,
      );
      if (inOpt) {
        optPos.add(posType);
      } else {
        reqPos.add(posType);
      }
    }
  }

  final List<String> parts = <String>[...reqPos];
  if (optPos.isNotEmpty) {
    parts.add('[${optPos.join(', ')}]');
  }
  if (named.isNotEmpty) {
    final List<String> sortedKeys = named.keys.toList()..sort();
    parts.add('{${sortedKeys.map((String k) => named[k]!).join(', ')}}');
  }
  final String tp = typeParams.isNotEmpty ? '<${typeParams.join(', ')}>' : '';
  return '$returnType Function$tp(${parts.join(', ')})';
}

String _extractFunctionTypePositionalType(
  List<_Token> tokens,
  int start,
  int end,
) {
  int k = start;
  while (k < end &&
      tokens[k].kind == _TokenKind.ident &&
      tokens[k].text == 'covariant') {
    k++;
  }
  if (end - k <= 1) {
    return _canonicalizeTypeTokens(tokens, k, end);
  }
  // If the last token is an identifier (not `Function`) and the preceding
  // tokens form a complete type (ending in an identifier, `>`, `?`, `)`, or `}`),
  // strip the trailing parameter name!
  final _Token last = tokens[end - 1];
  final _Token prev = tokens[end - 2];
  if (last.kind == _TokenKind.ident &&
      last.text != 'Function' &&
      (prev.kind == _TokenKind.ident ||
          prev.text == '>' ||
          prev.text == '?' ||
          prev.text == ')' ||
          prev.text == '}')) {
    return _canonicalizeTypeTokens(tokens, k, end - 1);
  }
  return _canonicalizeTypeTokens(tokens, k, end);
}

bool _needsSpaceBetweenTypeTokens(String prev, String cur) {
  if (cur == ',') {
    return false;
  }
  if (prev == ',') {
    return true;
  }
  final bool prevWord = _isIdentStart(prev.codeUnitAt(0));
  final bool curWord = _isIdentStart(cur.codeUnitAt(0));
  if (prevWord && curWord) {
    return true;
  }
  if ((prev == '>' || prev == '?' || prev == ')' || prev == '}') && curWord) {
    return true;
  }
  return false;
}

String _stripTypeArgs(String typeExpr) {
  final int lt = typeExpr.indexOf('<');
  final String head = lt == -1 ? typeExpr : typeExpr.substring(0, lt);
  return head.replaceAll('?', '').trim();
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

String _normalizeSlashes(String path) => path.replaceAll(r'\', '/');

String _parentDir(String relKey) {
  final int slash = relKey.lastIndexOf('/');
  return slash == -1 ? '' : relKey.substring(0, slash);
}

String _resolveRelativeKey(String baseDir, String relativeUri) {
  final List<String> parts = <String>[
    if (baseDir.isNotEmpty) ...baseDir.split('/'),
    ...relativeUri.split('/'),
  ];
  final List<String> resolved = <String>[];
  for (final String p in parts) {
    if (p.isEmpty || p == '.') {
      continue;
    }
    if (p == '..') {
      if (resolved.isNotEmpty) {
        resolved.removeLast();
      }
    } else {
      resolved.add(p);
    }
  }
  return resolved.join('/');
}

({String pkg, String relPath})? _parsePackageUri(String uri) {
  if (!uri.startsWith('package:')) {
    return null;
  }
  final String rest = uri.substring('package:'.length);
  final int slash = rest.indexOf('/');
  if (slash == -1) {
    return null;
  }
  return (pkg: rest.substring(0, slash), relPath: rest.substring(slash + 1));
}

List<String> _stringList(Object? raw) {
  if (raw is! List<Object?>) {
    return const <String>[];
  }
  return raw.map((Object? e) => e as String).toList();
}

Map<String, String> _stringMap(Object? raw) {
  if (raw is Map<String, Object?>) {
    return <String, String>{
      for (final MapEntry<String, Object?> e in raw.entries)
        e.key: (e.value as String?) ?? 'dynamic',
    };
  }
  if (raw is List<Object?>) {
    return <String, String>{for (final Object? item in raw) item as String: ''};
  }
  return const <String, String>{};
}

Map<String, Object?> _sortedStringMap(Map<String, String> map) {
  final List<String> keys = map.keys.toList()..sort();
  return <String, Object?>{for (final String k in keys) k: map[k]};
}
