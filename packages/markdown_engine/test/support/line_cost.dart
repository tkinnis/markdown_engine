// The counted bound on a line query's span reads.
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';

import 'line_oracle.dart' show blockChildren;

int _log2Ceil(int x) => x <= 1 ? 0 : (math.log(x) / math.ln2).ceil();

/// The number of children a line query searches below [p].
int fanOut(MarkdownBlockNode p) {
  if (p is DefinitionListNode) {
    int k = p.groups.length;
    for (final DefinitionGroup g in p.groups) {
      k += g.definitions.length;
      for (final List<MarkdownBlockNode> d in g.definitions) {
        k += d.length;
      }
    }
    return k;
  }
  return blockChildren(p).length;
}

/// `4 * sum over the parents searched (the document, then each path entry)
/// of (ceil(log2(k + 1)) + 1)`, the bound on child-span reads per call.
int childReadBound(MarkdownDocument doc, List<MarkdownBlockNode> path) {
  int sum = _log2Ceil(doc.blocks.length + 1) + 1;
  for (final MarkdownBlockNode p in path) {
    sum += _log2Ceil(fanOut(p) + 1) + 1;
  }
  return 4 * sum;
}

int footnoteCount(MarkdownDocument doc) {
  final MarkdownBlockNode? last = doc.blocks.isEmpty ? null : doc.blocks.last;
  return last is FootnoteSectionNode ? last.definitions.length : 0;
}

/// The longest run of definitions a lineOf call may scan: the definitions
/// of the largest group in a definition list on [path].
int runBound(List<MarkdownBlockNode> path) {
  int m = 0;
  for (final MarkdownBlockNode p in path) {
    if (p is DefinitionListNode) {
      for (final DefinitionGroup g in p.groups) {
        m = math.max(m, g.definitions.length);
      }
    }
  }
  return m;
}
