import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

const MarkdownEngine _engine = MarkdownEngine();

Widget _host(
  MarkdownDocumentReader reader,
  MarkdownBuilderDelegates delegates,
) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 600,
        height: 600,
        child: ValueListenableBuilder<MarkdownDocument>(
          valueListenable: reader,
          builder: (BuildContext _, MarkdownDocument doc, Widget? _) =>
              MarkdownView.document(document: doc, delegates: delegates),
        ),
      ),
    ),
  );
}

void main() {
  group('MarkdownDocumentReader driving MarkdownView', () {
    const String definition = '[ref]: https://example.com/v1\n';
    final String base =
        '<details><summary>Sum</summary>\n\nHidden body\n\n</details>\n\n'
        '```dart\nfirst\n```\n\n'
        '${'Paragraph line with filler words.\n\n' * 150}'
        '$definition';

    testWidgets(
      'unchanged blocks keep their subtrees across every update route',
      (WidgetTester tester) async {
        // Mutations: drop reconcileBlockIds after a background parse; ignore the
        // reconciled ids when keying block subtrees.
        expect(
          base.length,
          greaterThan(MarkdownDocumentReader.defaultSyncThreshold),
        );
        int codeBuilds = 0;
        final MarkdownDocumentReader reader = MarkdownDocumentReader();
        addTearDown(reader.dispose);
        await tester.pumpWidget(
          _host(
            reader,
            MarkdownBuilderDelegates(
              buildersReadPositionsLate: true,
              codeBlockBuilder: (BuildContext _, CodeBlockNode node) {
                codeBuilds++;
                return Text('code:${node.literal.trim()}');
              },
            ),
          ),
        );

        await tester.runAsync(() => reader.update(base));
        await tester.pump();
        expect(reader.backgroundParseCount, 1);
        expect(codeBuilds, 1);
        expect(find.text('Hidden body'), findsNothing);
        await tester.tap(find.text('Sum'));
        await tester.pump();
        expect(find.text('Hidden body'), findsOneWidget);
        final MarkdownDocument settled = reader.document;
        codeBuilds = 0;

        // A synchronous incremental edit.
        const String top = 'Top.\n\n';
        await reader.update(
          '$top$base',
          edit: MarkdownTextEdit.lengths(
            startOffset: 0,
            deletedLength: 0,
            insertedLength: top.length,
          ),
        );
        await tester.pump();
        expect(reader.backgroundParseCount, 1);
        expect(reader.document.blocks[1].blockId, settled.blocks.first.blockId);
        expect(codeBuilds, 0);
        expect(find.text('Hidden body'), findsOneWidget);

        // An Undo without an edit parses in the background.
        await tester.runAsync(() => reader.update(base));
        await tester.pump();
        expect(reader.backgroundParseCount, 2);
        expect(
          reader.document.blocks.first.blockId,
          settled.blocks.first.blockId,
        );
        expect(codeBuilds, 0);
        expect(find.text('Hidden body'), findsOneWidget);

        // An edit whose reparse plan is full parses in the background.
        const String replacement = '[ref]: https://example.com/v2\n';
        final int definitionStart = base.length - definition.length;
        await tester.runAsync(
          () => reader.update(
            base.replaceRange(definitionStart, null, replacement),
            edit: MarkdownTextEdit.lengths(
              startOffset: definitionStart,
              deletedLength: definition.length,
              insertedLength: replacement.length,
            ),
          ),
        );
        await tester.pump();
        expect(reader.backgroundParseCount, 3);
        expect(
          reader.document.blocks.first.blockId,
          settled.blocks.first.blockId,
        );
        expect(codeBuilds, 0);
        expect(find.text('Hidden body'), findsOneWidget);
      },
    );

    for (final bool background in <bool>[false, true]) {
      testWidgets('an emptied document never revives a retired span handle '
          '(${background ? 'background' : 'synchronous'})', (
        WidgetTester tester,
      ) async {
        // Mutations: reissue block ids after the empty document; drop the id
        // generation when parseIncremental returns an empty document.
        final Map<String, ValueListenable<SourceSpan>> handles =
            <String, ValueListenable<SourceSpan>>{};
        final MarkdownDocumentReader reader = MarkdownDocumentReader(
          syncThreshold: background
              ? 0
              : MarkdownDocumentReader.defaultSyncThreshold,
        );
        addTearDown(reader.dispose);
        await tester.pumpWidget(
          _host(
            reader,
            MarkdownBuilderDelegates(
              buildersReadPositionsLate: true,
              codeBlockBuilder: (BuildContext context, CodeBlockNode node) {
                handles[node.literal.trim()] = MarkdownBlockScope.spanOf(
                  context,
                );
                return Text('code:${node.literal.trim()}');
              },
            ),
          ),
        );

        Future<void> apply(String source, MarkdownTextEdit? edit) async {
          if (background) {
            await tester.runAsync(() => reader.update(source, edit: edit));
          } else {
            await reader.update(source, edit: edit);
          }
        }

        const String alpha = '```\nAlpha\n```\n';
        const String fresh = '```\nFresh\n```\n';
        await apply(
          alpha,
          const MarkdownTextEdit.lengths(
            startOffset: 0,
            deletedLength: 0,
            insertedLength: 0,
          ),
        );
        await tester.pump();
        final ValueListenable<SourceSpan> alphaHandle = handles['Alpha']!;

        await apply(
          '',
          MarkdownTextEdit.lengths(
            startOffset: 0,
            deletedLength: alpha.length,
            insertedLength: 0,
          ),
        );
        await apply(fresh, null);
        await apply(
          'Another.\n\n$fresh',
          const MarkdownTextEdit.lengths(
            startOffset: 0,
            deletedLength: 0,
            insertedLength: 10,
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(handles['Fresh'], isNotNull);
        expect(identical(handles['Fresh'], alphaHandle), isFalse);
        expect(
          reader.document.blocks.map((MarkdownBlockNode b) => b.blockId),
          isNot(contains(_engine.parse(alpha).blocks.single.blockId)),
        );
      });
    }
  });
}
