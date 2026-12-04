import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';

/// Parses [source] with [engine] and [options] inside a background [Isolate],
/// materializing [resolveInBackground] facets prior to `Isolate.exit` and
/// falling back synchronously if spawning an isolate fails with
/// [IsolateSpawnException].
Future<MarkdownDocument> parseMarkdownInBackground(
  MarkdownEngine engine,
  String source,
  MarkdownOptions options, {
  Set<MarkdownDocumentFacet> resolveInBackground =
      const <MarkdownDocumentFacet>{},
}) {
  return parseMarkdownWithIsolateRunner(
    engine,
    source,
    options,
    resolveInBackground: resolveInBackground,
  );
}

/// Executes [MarkdownEngine.parse] via [runIsolate] (defaulting to
/// [Isolate.run]), materializing [resolveInBackground] facets inside the
/// worker computation and falling back to synchronous execution on
/// [IsolateSpawnException].
Future<MarkdownDocument> parseMarkdownWithIsolateRunner(
  MarkdownEngine engine,
  String source,
  MarkdownOptions options, {
  Set<MarkdownDocumentFacet> resolveInBackground =
      const <MarkdownDocumentFacet>{},
  Future<MarkdownDocument> Function(MarkdownDocument Function() computation)?
  runIsolate,
}) async {
  final Future<MarkdownDocument> Function(MarkdownDocument Function()) runner =
      runIsolate ?? Isolate.run<MarkdownDocument>;
  if (resolveInBackground.isEmpty) {
    try {
      return await runner(() => engine.parse(source, options: options));
    } on IsolateSpawnException {
      return engine.parse(source, options: options);
    }
  }
  try {
    return await runner(() {
      final MarkdownDocument doc = engine.parse(source, options: options);
      doc.resolveFacets(resolveInBackground);
      return doc;
    });
  } on IsolateSpawnException {
    final MarkdownDocument doc = engine.parse(source, options: options);
    doc.resolveFacets(resolveInBackground);
    return doc;
  }
}
