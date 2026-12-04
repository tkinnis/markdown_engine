import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/delegates.dart'
    show hasConsumerNodeBuilders, hasInlineConsumerBuilders;

Widget _alert(BuildContext c, AlertNode n, Widget b) => b;
Widget _notes(BuildContext c, FootnoteSectionNode n, List<Widget> w) =>
    const SizedBox();
Widget _items(BuildContext c, DefinitionListNode n, List<Widget> w) =>
    const SizedBox();
Widget _front(BuildContext c, FrontmatterNode n) => const SizedBox();
Widget _abbr(BuildContext c, AbbrInlineNode n, Widget w) => w;

void main() {
  group('delegates value semantics', () {
    // Mutation: drop abbrBuilder (or any one of the five) from `==`, from
    // `copyWith`, or from the precomputed consumer-builder flags.
    final List<MarkdownBuilderDelegates Function()> single =
        <MarkdownBuilderDelegates Function()>[
          () => const MarkdownBuilderDelegates(alertBuilder: _alert),
          () => const MarkdownBuilderDelegates(footnoteSectionBuilder: _notes),
          () => const MarkdownBuilderDelegates(definitionListBuilder: _items),
          () => const MarkdownBuilderDelegates(frontmatterBuilder: _front),
          () => const MarkdownBuilderDelegates(abbrBuilder: _abbr),
        ];

    test('defaults are null and the flags are false', () {
      const MarkdownBuilderDelegates d = MarkdownBuilderDelegates();
      expect(d.alertBuilder, isNull);
      expect(d.footnoteSectionBuilder, isNull);
      expect(d.definitionListBuilder, isNull);
      expect(d.frontmatterBuilder, isNull);
      expect(d.abbrBuilder, isNull);
      expect(hasConsumerNodeBuilders(d), isFalse);
      expect(hasInlineConsumerBuilders(d), isFalse);
    });

    test('each builder is its own equality and flag dimension', () {
      const MarkdownBuilderDelegates base = MarkdownBuilderDelegates();
      for (int i = 0; i < single.length; i++) {
        final MarkdownBuilderDelegates d = single[i]();
        expect(d == base, isFalse, reason: 'field $i in ==');
        expect(base == d, isFalse, reason: 'field $i in == (reverse)');
        expect(d, single[i]());
        expect(d.hashCode, single[i]().hashCode);
        expect(
          base.copyWith(
            alertBuilder: d.alertBuilder,
            footnoteSectionBuilder: d.footnoteSectionBuilder,
            definitionListBuilder: d.definitionListBuilder,
            frontmatterBuilder: d.frontmatterBuilder,
            abbrBuilder: d.abbrBuilder,
          ),
          d,
        );
        expect(hasConsumerNodeBuilders(d), isTrue, reason: 'field $i');
        expect(hasInlineConsumerBuilders(d), i == 4, reason: 'field $i');
        for (int j = 0; j < single.length; j++) {
          if (i != j) {
            expect(single[i]() == single[j](), isFalse);
          }
        }
      }
    });
  });
}
