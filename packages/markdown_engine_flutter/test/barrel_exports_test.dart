import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

void main() {
  test('the barrel exports the reader support types', () {
    // Mutation: drop MarkdownDocumentFacet, MarkdownReparsePlan,
    // MarkdownTextEdit or reconcileBlockIds from the barrel's show list.
    final MarkdownDocumentReader reader = MarkdownDocumentReader(
      resolveInBackground: const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.outline,
      },
    );
    addTearDown(reader.dispose);
    const MarkdownTextEdit edit = MarkdownTextEdit.lengths(
      startOffset: 0,
      deletedLength: 0,
      insertedLength: 1,
    );
    final MarkdownDocument previous = const MarkdownEngine().parse('a\n');
    final MarkdownDocument next = const MarkdownEngine().parse('b\n');
    expect(
      IncrementalMarkdownParser().plan(previous, 'ba\n', edit: edit),
      isA<MarkdownReparsePlan>(),
    );
    expect(reconcileBlockIds(previous, next).blocks, hasLength(1));
    expect(reader.resolveInBackground, hasLength(1));
  });

  test('the barrel exports the link and image delegate types', () {
    // Mutation: drop MarkdownImageRefusal, MarkdownImageRequest,
    // MarkdownImageRequestBuilder or MarkdownLinkFilter from the show list.
    final MarkdownLinkFilter filter = (String d) => true;
    final MarkdownImageRequestBuilder builder = (
      BuildContext c,
      MarkdownImageRequest r,
    ) => null;
    final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
      linkFilter: filter,
      imageRequestBuilder: builder,
    );
    expect(delegates.linkFilter, same(filter));
    expect(MarkdownImageRefusal.values, hasLength(3));
  });
}
