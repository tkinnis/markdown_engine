import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/src/block_scope.dart'
    show MarkdownStreamIdentity, topLevelSlotIdOf;

/// Finds the row a view builds the top-level [block] in, in a static document
/// and in a stream none of whose text was replaced.
Finder findTopLevelBlock(MarkdownBlockNode block, {bool skipOffstage = true}) {
  final Set<Key> keys = <Key>{
    for (final MarkdownStreamIdentity? stream in <MarkdownStreamIdentity?>[
      null,
      const MarkdownStreamIdentity(AlwaysStoppedAnimation<bool>(true)),
    ])
      ValueKey<String>(topLevelSlotIdOf(block, stream: stream)),
  };
  return find.byWidgetPredicate(
    (Widget widget) => keys.contains(widget.key),
    description: 'the row of ${block.runtimeType} ${block.blockId}',
    skipOffstage: skipOffstage,
  );
}
