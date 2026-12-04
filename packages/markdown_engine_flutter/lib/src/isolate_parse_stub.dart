import 'package:markdown_engine/markdown_engine.dart';

/// Fallback async parser used on platforms without `dart:isolate` (such as Web).
Future<MarkdownDocument> parseMarkdownInBackground(
  MarkdownEngine engine,
  String source,
  MarkdownOptions options, {
  Set<MarkdownDocumentFacet> resolveInBackground =
      const <MarkdownDocumentFacet>{},
}) {
  return Future<MarkdownDocument>.microtask(() {
    final MarkdownDocument doc = engine.parse(source, options: options);
    doc.resolveFacets(resolveInBackground);
    return doc;
  });
}
