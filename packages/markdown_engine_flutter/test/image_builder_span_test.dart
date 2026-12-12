// An image builder receives an image node whose span slices the image's own
// source inside a list item and a block quote, before and after an
// incremental edit above it, whether builders read positions late or not.
//
// Each test names the mutation that fails it.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

const String _image = '![alt](i.png)';

/// The line the edit inserts above the image's block.
const String _inserted = 'Lead.\n\n';

/// One image builder call: the node it received, the live span of its
/// enclosing block, that block span when the call ran, and the source of the
/// document being built.
typedef _Build = (
  ImageNode node,
  ValueListenable<SourceSpan> block,
  SourceSpan blockAtBuild,
  String source,
);

Widget _host(MarkdownDocument doc, MarkdownBuilderDelegates delegates) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 800,
            child: MarkdownView.document(
              document: doc,
              scrollable: false,
              delegates: delegates,
            ),
          ),
        ),
      ),
    );

/// The slice of [source] that [start] to `start + _image.length` covers, or
/// a marker when that range is outside [source].
String _sliceAt(String source, int start) {
  final int end = start + _image.length;
  if (start < 0 || end > source.length) {
    return '<out of range: $start>';
  }
  return source.substring(start, end);
}

void main() {
  const Map<String, String> sources = <String, String>{
    'a list item': '- a $_image b',
    'a block quote': '> $_image',
  };

  for (final MapEntry<String, String> entry in sources.entries) {
    for (final bool late in <bool>[false, true]) {
      // Mutation: the identity map from each text position to its block's
      // start (the text read as if it began where its block does), which
      // puts the image two bytes before its source.
      testWidgets('an image in ${entry.key} spans its own source before and '
          'after an edit above it, buildersReadPositionsLate: $late', (
        WidgetTester tester,
      ) async {
        final List<_Build> builds = <_Build>[];
        String building = '';
        final MarkdownBuilderDelegates delegates = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.load,
          buildersReadPositionsLate: late,
          imageBuilder: (BuildContext context, ImageNode node) {
            final ValueListenable<SourceSpan> block = MarkdownBlockScope.spanOf(
              context,
            );
            builds.add((node, block, block.value, building));
            return Text(node.alt);
          },
        );

        final String source0 = entry.value;
        building = source0;
        final IncrementalParseResult r0 = _parser.parseIncremental(source0);
        await tester.pumpWidget(_host(r0.document, delegates));
        expect(builds, isNotEmpty);
        for (final _Build b in builds) {
          final SourceSpan span = b.$1.span;
          expect(
            b.$4.substring(span.startOffset, span.endOffset),
            _image,
            reason: 'before the edit',
          );
          expect(span.startLine, 1);
        }
        final int firstBuilds = builds.length;

        final String source1 = '$_inserted$source0';
        building = source1;
        final IncrementalParseResult r1 = _parser.parseIncremental(
          source1,
          previousResult: r0,
          editStartOffset: 0,
          editOldEndOffset: 0,
          editNewEndOffset: _inserted.length,
        );
        await tester.pumpWidget(_host(r1.document, delegates));

        // A call after the edit receives the moved node.
        for (final _Build b in builds.sublist(firstBuilds)) {
          final SourceSpan span = b.$1.span;
          expect(
            b.$4.substring(span.startOffset, span.endOffset),
            _image,
            reason: 'a build after the edit',
          );
          expect(span.startLine, 3);
        }
        // Read early, the builder runs again for the moved node; read late,
        // the built subtree is kept and reads the move from its block.
        expect(builds.length, late ? firstBuilds : greaterThan(firstBuilds));
        // The node of the last call, read late through its block's live
        // span, slices the image in the edited source.
        final _Build last = builds.last;
        final SourceSpan blockNow = last.$2.value;
        final int shifted =
            last.$1.span.startOffset +
            blockNow.startOffset -
            last.$3.startOffset;
        expect(_sliceAt(source1, shifted), _image, reason: 'read late');
        expect(
          last.$1.span.startLine + blockNow.startLine - last.$3.startLine,
          3,
          reason: 'read late',
        );
      });
    }
  }
}
