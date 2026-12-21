// GitHub's file-view wrappers and direction marks, the element each block
// draws there, and each block's direction role: githubFileViewWrappers,
// githubAutoDirectionTags, githubDrawnElementOf, directionRoleOf and
// directionRoleOfPart, held to the documented table over a node of every
// block kind and to every recorded `file`-mode fixture, block by block.
//
// Each test names the mutation that fails it.

import 'dart:io';
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlBuilderFacts,
        HtmlElement,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        htmlTagNameOf;
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_corpus_eval.dart';
import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';
import 'support/showcase.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _defaults = MarkdownOptions();

MarkdownDocument _parse(String source, {MarkdownOptions options = _github}) =>
    _engine.parse(source, options: options);

/// [previous] edited into [source] through the incremental parser.
MarkdownDocument _reparse(MarkdownDocument previous, String source) =>
    const IncrementalMarkdownParser()
        .parseIncremental(
          source,
          previousDocument: previous,
          options: previous.options,
        )
        .document;

/// Every block of [document] that [test] accepts, in document order.
List<MarkdownBlockNode> _blocksWhere(
  MarkdownDocument document,
  bool Function(MarkdownBlockNode block) test,
) {
  final List<MarkdownBlockNode> found = <MarkdownBlockNode>[];
  visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
    if (node is MarkdownBlockNode && test(node)) {
      found.add(node);
    }
  });
  return found;
}

/// The first block of type [T] that [source] parses to under [options].
T _first<T extends MarkdownBlockNode>(
  String source, {
  MarkdownOptions options = _github,
  bool Function(T block)? where,
}) {
  final List<MarkdownBlockNode> found = _blocksWhere(
    _parse(source, options: options),
    (MarkdownBlockNode b) => b is T && (where == null || where(b)),
  );
  expect(found, isNotEmpty, reason: 'no $T in $source');
  return found.first as T;
}

/// The first block of type [T] in [source] that [where] accepts, with the
/// placement the Markdown containers around it give it.
({T node, GithubBlockPlacement placement}) _placedFirst<
  T extends MarkdownBlockNode
>(String source, {bool Function(T block)? where}) {
  ({T node, GithubBlockPlacement placement})? found;
  visitShowcaseNodes(_parse(source), (List<Object> ancestors, Object node) {
    if (found != null || node is! T || (where != null && !where(node))) {
      return;
    }
    GithubBlockPlacement placement = GithubBlockPlacement.topLevel;
    for (final Object ancestor in ancestors) {
      if (ancestor is MarkdownBlockNode) {
        placement = placement.within(ancestor);
      }
    }
    found = (node: node, placement: placement);
  });
  expect(found, isNotNull, reason: 'no $T in $source');
  return found!;
}

String _describe(GithubDrawnElement e) =>
    '${e.tag} ${e.mark.name} ${e.wrapper?.name ?? '-'}';

/// One block with the slot a walk of its tree gives it.
typedef _Slotted = ({MarkdownBlockNode node, DirectionSlot slot});

/// Walks [blocks] as a walk of the tree fills slots: a list item's blocks
/// sit in a tight item when the list calls that item tight, a
/// `presentation` wrapper's child takes the wrapper's direction, a Markdown
/// definition group's blocks sit in that group, and an HTML block's
/// resolved blocks stand where it does.
void _walkSlots(
  List<MarkdownBlockNode> blocks,
  DirectionSlot slot,
  void Function(MarkdownBlockNode node, DirectionSlot slot) visit,
) {
  for (final MarkdownBlockNode node in blocks) {
    visit(node, slot);
    switch (node) {
      case HtmlBlockNode():
        _walkSlots(node.resolvedBlocks, slot, visit);
      case AlignedBlockNode():
        final DirectionSlot inner =
            rawAlignedScope(node) == AlignedBlockScope.presentation
            ? DirectionSlot(presented: rawAlignedDirection(node))
            : DirectionSlot.root;
        _walkSlots(node.children, inner, visit);
      case ListNode():
        for (int i = 0; i < node.items.length; i++) {
          visit(node.items[i], DirectionSlot.root);
          _walkSlots(
            node.items[i].children,
            DirectionSlot(inTightItem: node.isItemTight(i)),
            visit,
          );
        }
      case BlockQuoteNode():
        _walkSlots(node.children, DirectionSlot.root, visit);
      case AlertNode():
        _walkSlots(node.children, DirectionSlot.root, visit);
      case DetailsBlockNode():
        _walkSlots(node.children, DirectionSlot.root, visit);
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode def in node.definitions) {
          visit(def, DirectionSlot.root);
          _walkSlots(def.children, DirectionSlot.root, visit);
        }
      case DefinitionListNode():
        final DirectionSlot inner = rawDefinitionListFromHtml(node)
            ? DirectionSlot.root
            : const DirectionSlot(inMarkdownDefinitionGroup: true);
        for (final DefinitionGroup group in node.groups) {
          for (final List<MarkdownBlockNode> body in group.definitions) {
            _walkSlots(body, inner, visit);
          }
        }
      case FigureBlockNode():
        _walkSlots(node.children, DirectionSlot.root, visit);
      default:
        break;
    }
  }
}

/// Every block of [document] with its slot, in document order.
List<_Slotted> _slotted(MarkdownDocument document) {
  final List<_Slotted> out = <_Slotted>[];
  _walkSlots(
    document.blocks,
    DirectionSlot.root,
    (MarkdownBlockNode node, DirectionSlot slot) =>
        out.add((node: node, slot: slot)),
  );
  return out;
}

/// The role of the first block of type [T] in [source] under its walked
/// slot.
DirectionRole _roleOfFirst<T extends MarkdownBlockNode>(
  String source, {
  MarkdownOptions options = _github,
  bool Function(T block)? where,
}) {
  final MarkdownDocument document = _parse(source, options: options);
  for (final _Slotted s in _slotted(document)) {
    final MarkdownBlockNode node = s.node;
    if (node is T && (where == null || where(node))) {
      return directionRoleOf(node, s.slot, options: options);
    }
  }
  fail('no $T in $source');
}

/// GitHub's file view of one fixture as a browser reads it: the recorded
/// HTML with only the page wrapper removed, so every wrapper and every
/// `dir` GitHub wrote is still there.
final class _Recording {
  _Recording(String html)
    : tree = buildHtmlTree(
        stripFileViewPageWrapper(html),
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: false,
        facts: HtmlBuilderFacts.specification,
        budgets: const MarkdownBudgets(),
        surface: null,
      );

  final HtmlTree tree;

  String tagOf(HtmlElement element) => htmlTagNameOf(element.tagId, tree.names);

  String? attributeOf(HtmlElement element, String name) {
    for (final HtmlAttribute attribute in element.attrs) {
      if (attribute.name == name) {
        return attribute.value;
      }
    }
    return null;
  }

  bool hasClass(HtmlElement element, String className) =>
      (attributeOf(element, 'class') ?? '').split(' ').contains(className);

  static List<HtmlElement> elementsOf(HtmlElement element) =>
      element.children.whereType<HtmlElement>().toList();
}

/// What pairing a fixture's blocks with its recording found.
final class _PairingReport {
  /// The (block, recorded element) pairs, as `fixture: kind -> tag`.
  final List<String> paired = <String>[];

  /// The places where the blocks and the recorded elements did not line up.
  final List<String> unpaired = <String>[];

  /// Drawn-element mismatches.
  final List<String> drawnMismatches = <String>[];

  /// Role mismatches.
  final List<String> roleMismatches = <String>[];

  /// Roles of blocks and parts checked against a recorded `dir`.
  int rolesChecked = 0;

  /// Recorded elements GitHub marked `dir="auto"` that a block or part with
  /// role `own` stands for.
  int autoMarksMatched = 0;

  /// The recorded elements whose `dir` a block's or part's role accounts
  /// for: `own` with `dir="auto"`, explicit with the `dir` written.
  final Set<HtmlElement> accounted = Set<HtmlElement>.identity();

  /// The recordings walked, by fixture id.
  final Map<String, _Recording> recordings = <String, _Recording>{};
}

/// The fences GitHub's file view draws as diagram placeholders and the
/// engine draws as highlighted code: the one place the drawn element follows
/// the engine's drawing, not the recording.
const Set<String> _enrichedFencesDrawnAsCode = <String>{
  'geojson',
  'topojson',
  'stl',
};

/// Whether [node] is a fence GitHub's file view enriches that the engine
/// draws as highlighted code.
bool _isEnrichedFenceDrawnAsCode(MarkdownBlockNode node) =>
    node is CodeBlockNode &&
    node.isFenced &&
    _enrichedFencesDrawnAsCode.contains(node.language?.toLowerCase());

/// Fixtures whose engine tree differs from GitHub's by their recorded
/// exception, so their blocks do not line up with the recorded elements.
const Map<String, String> _treeExceptions = <String, String>{
  'container-nesting-cap':
      'the engine stops nesting quotes and lists at its depth limit, where '
      'GitHub keeps nesting them',
  'html5-raw-end-ul':
      'the raw `</ul>` leaves `<li>next</li>` bare at the top level, which the '
      'engine draws as a one-item bullet list where GitHub writes the bare '
      'item',
  'frontmatter-toml':
      'GitHub draws the leading `+++` block as a paragraph, which the engine '
      'reads as a frontmatter node',
  'math-in-footnote-fence':
      'GitHub draws the `math` fence inside the footnote as a `<pre>`, which '
      'the engine draws as display math',
};

/// Fixtures where GitHub draws a block in an element the documented table
/// does not model, with the reason; the role is checked as for any block.
const Map<String, String> _drawnElementExceptions = <String, String>{
  'heading-slug-empty':
      'GitHub writes a heading whose text is only `***` as a bare `h3` with '
      'no permalink wrapper, marked `dir="auto"` as the wrapper is',
};

/// The inline formatting elements HTML's tree construction reopens around
/// blocks that follow an unclosed one: a block inside one is GitHub's
/// element for the engine's block.
const Set<String> _reopenedFormattingTags = <String>{
  'a',
  'b',
  'big',
  'code',
  'em',
  'font',
  'i',
  'nobr',
  's',
  'small',
  'strike',
  'strong',
  'tt',
  'u',
};

/// Pairs blocks with the recorded elements GitHub drew for them, sibling
/// list by sibling list, and checks each pair's drawn element and role.
final class _Pairing {
  _Pairing(this.id, this.recording, this.options, this.report);

  final String id;
  final _Recording recording;
  final MarkdownOptions options;
  final _PairingReport report;

  /// Whether [node] in [slot] writes no element of its own: an anonymous
  /// paragraph, and a paragraph or `$$` display math in a tight item, which
  /// GitHub writes with no `<p>`.
  static bool _drawsNoElement(MarkdownBlockNode node, DirectionSlot slot) =>
      switch (node) {
        ParagraphNode() => isAnonymousParagraph(node) || slot.inTightItem,
        MathBlockNode() => !rawMathBlockIsFenced(node) && slot.inTightItem,
        _ => false,
      };

  /// The blocks [blocks] draws in [slot] as sibling elements: an HTML
  /// block's resolved blocks stand for themselves; a block that writes no
  /// element is checked as `parent` and left out.
  List<_Slotted> _units(List<MarkdownBlockNode> blocks, DirectionSlot slot) {
    final List<_Slotted> units = <_Slotted>[];
    for (final MarkdownBlockNode node in blocks) {
      if (node is HtmlBlockNode) {
        expect(
          directionRoleOf(node, slot, options: options),
          DirectionRole.transparent,
          reason: '$id: HtmlBlockNode',
        );
        units.addAll(_units(node.resolvedBlocks, slot));
        continue;
      }
      if (_drawsNoElement(node, slot)) {
        report.rolesChecked++;
        final DirectionRole role = directionRoleOf(
          node,
          slot,
          options: options,
        );
        if (role != DirectionRole.parent) {
          report.roleMismatches.add(
            '$id: bare ${node.runtimeType} role $role, expected parent',
          );
        }
        continue;
      }
      units.add((node: node, slot: slot));
    }
    return units;
  }

  /// [elements] with each reopened formatting element replaced by the
  /// block elements inside it: such an element stands between blocks, and
  /// draws none of its own.
  List<HtmlElement> _blockElements(List<HtmlElement> elements) {
    final List<HtmlElement> out = <HtmlElement>[];
    for (final HtmlElement element in elements) {
      if (_reopenedFormattingTags.contains(recording.tagOf(element))) {
        out.addAll(_blockElements(_Recording.elementsOf(element)));
      } else {
        out.add(element);
      }
    }
    return out;
  }

  void siblings(
    List<MarkdownBlockNode> blocks,
    DirectionSlot slot,
    GithubBlockPlacement placement,
    List<HtmlElement> recorded,
    String where,
  ) {
    final List<_Slotted> units = _units(blocks, slot);
    final List<HtmlElement> elements = _blockElements(recorded);
    if (units.length == elements.length) {
      for (int i = 0; i < units.length; i++) {
        block(units[i].node, units[i].slot, placement, elements[i]);
      }
      return;
    }
    report.unpaired.add(
      '$id $where: ${units.length} blocks '
      '(${units.map((_Slotted u) => u.node.runtimeType).join(', ')}), '
      '${elements.length} elements '
      '(${elements.map(recording.tagOf).join(', ')})',
    );
    // Where the two lists differ in length, the blocks before the first
    // place they part and after the last are still paired, each while the
    // element it draws is the recorded one.
    int head = 0;
    while (head < units.length &&
        head < elements.length &&
        _drawsAs(units[head].node, placement, elements[head])) {
      block(units[head].node, units[head].slot, placement, elements[head]);
      head++;
    }
    int unit = units.length - 1;
    int element = elements.length - 1;
    while (unit >= head &&
        element >= head &&
        _drawsAs(units[unit].node, placement, elements[element])) {
      block(units[unit].node, units[unit].slot, placement, elements[element]);
      unit--;
      element--;
    }
  }

  /// Whether [node], sitting in [placement], draws the element [element]
  /// records, by tag.
  bool _drawsAs(
    MarkdownBlockNode node,
    GithubBlockPlacement placement,
    HtmlElement element,
  ) =>
      githubDrawnElementOf(node, options: options, placement: placement).tag ==
      recording.tagOf(_drawnIn(node, element));

  /// The element of [element], GitHub's element for a block, that carries
  /// the block's content: the footnotes list inside the footnotes section.
  HtmlElement _drawnIn(MarkdownBlockNode node, HtmlElement element) {
    if (node is FootnoteSectionNode) {
      return _Recording.elementsOf(
        element,
      ).firstWhere((HtmlElement e) => recording.tagOf(e) == 'ol');
    }
    return element;
  }

  void _checkRole(DirectionRole role, HtmlElement drawn, String what) {
    if (role == DirectionRole.transparent) {
      return;
    }
    report.rolesChecked++;
    final String? dir = recording.attributeOf(drawn, 'dir');
    final bool ok = switch (role.kind) {
      DirectionRoleKind.own => dir == 'auto',
      DirectionRoleKind.parent => dir == null,
      DirectionRoleKind.explicit =>
        dir != null && parseHtmlDirValue(dir) == role.direction,
      DirectionRoleKind.transparent => true,
    };
    if (role.kind == DirectionRoleKind.own && ok) {
      report.autoMarksMatched++;
    }
    if (ok && role.kind != DirectionRoleKind.parent) {
      report.accounted.add(drawn);
    }
    if (!ok) {
      report.roleMismatches.add(
        '$id: $what role $role, recorded <${recording.tagOf(drawn)}'
        '${dir == null ? '' : ' dir="$dir"'}>',
      );
    }
  }

  void _checkDrawn(
    MarkdownBlockNode node,
    GithubBlockPlacement placement,
    HtmlElement element,
  ) {
    final GithubDrawnElement drawn = githubDrawnElementOf(
      node,
      options: options,
      placement: placement,
    );
    final HtmlElement recorded = _drawnIn(node, element);
    final String recordedTag = recording.tagOf(recorded);
    if (_isEnrichedFenceDrawnAsCode(node)) {
      expect(recordedTag, 'section', reason: '$id $node');
      expect(drawn.wrapper, GithubFileViewWrapper.highlightedFence);
      return;
    }
    // The footnotes list carries no class; every other wrapper's element is
    // the wrapper itself, named by its class.
    final String? className =
        drawn.wrapper == GithubFileViewWrapper.footnoteSection
        ? null
        : drawn.wrapper?.className;
    final bool classOk =
        className == null || recording.hasClass(recorded, className);
    report.paired.add('$id: ${node.runtimeType} -> $recordedTag');
    if ((drawn.tag != recordedTag || !classOk) &&
        !_drawnElementExceptions.containsKey(id)) {
      report.drawnMismatches.add(
        '$id: ${node.runtimeType} drawn ${_describe(drawn)}, recorded '
        '<$recordedTag class="${recording.attributeOf(recorded, 'class')}">',
      );
    }
  }

  void block(
    MarkdownBlockNode node,
    DirectionSlot slot,
    GithubBlockPlacement placement,
    HtmlElement element,
  ) {
    _checkDrawn(node, placement, element);
    final GithubBlockPlacement inner = placement.within(node);
    final DirectionRole role = directionRoleOf(node, slot, options: options);
    if (_isEnrichedFenceDrawnAsCode(node)) {
      // A highlighted fence to the engine, `own` by its wrapper; GitHub's
      // placeholder carries no mark.
      expect(role, DirectionRole.own, reason: '$id $node');
    } else {
      _checkRole(role, _drawnIn(node, element), '${node.runtimeType}');
    }
    final String where = '${node.runtimeType} ${node.blockId}';
    switch (node) {
      case AlignedBlockNode():
        if (rawAlignedScope(node) == AlignedBlockScope.presentation) {
          block(
            node.children.single,
            DirectionSlot(presented: rawAlignedDirection(node)),
            inner,
            element,
          );
        } else {
          siblings(
            node.children,
            DirectionSlot.root,
            inner,
            _Recording.elementsOf(element),
            where,
          );
        }
      case BlockQuoteNode():
        siblings(
          node.children,
          DirectionSlot.root,
          inner,
          _Recording.elementsOf(element),
          where,
        );
      case AlertNode():
        final List<HtmlElement> parts = _Recording.elementsOf(element);
        final HtmlElement title = parts.removeAt(0);
        expect(recording.hasClass(title, 'markdown-alert-title'), isTrue);
        _checkRole(
          directionRoleOfPart(DirectionPart.alertTitle, HtmlDirection.none),
          title,
          'alert title',
        );
        siblings(node.children, DirectionSlot.root, inner, parts, where);
      case DetailsBlockNode():
        final List<HtmlElement> parts = _Recording.elementsOf(element);
        if (parts.isNotEmpty && recording.tagOf(parts.first) == 'summary') {
          _checkRole(
            directionRoleOfPart(
              DirectionPart.summary,
              rawDetailsSummaryDirection(node),
            ),
            parts.removeAt(0),
            'summary',
          );
        }
        siblings(node.children, DirectionSlot.root, inner, parts, where);
      case ListNode():
        final List<HtmlElement> items = _Recording.elementsOf(
          element,
        ).where((HtmlElement e) => recording.tagOf(e) == 'li').toList();
        if (items.length != node.items.length) {
          report.unpaired.add('$id $where: items');
          return;
        }
        for (int i = 0; i < items.length; i++) {
          final ListItemNode item = node.items[i];
          _checkRole(
            directionRoleOf(item, DirectionSlot.root, options: options),
            items[i],
            'li',
          );
          siblings(
            item.children,
            DirectionSlot(inTightItem: node.isItemTight(i)),
            inner.within(item),
            _Recording.elementsOf(items[i]),
            '$where item $i',
          );
        }
      case FootnoteSectionNode():
        final HtmlElement list = _drawnIn(node, element);
        final List<HtmlElement> items = _Recording.elementsOf(list);
        if (items.length != node.definitions.length) {
          report.unpaired.add('$id $where: footnotes');
          return;
        }
        for (int i = 0; i < items.length; i++) {
          final FootnoteDefinitionNode def = node.definitions[i];
          _checkRole(
            directionRoleOf(def, DirectionSlot.root, options: options),
            items[i],
            'footnote li',
          );
          siblings(
            def.children,
            DirectionSlot.root,
            inner.within(def),
            _Recording.elementsOf(items[i]),
            '$where footnote $i',
          );
        }
      case TableNode():
        final List<HtmlElement> cells = <HtmlElement>[];
        void collect(HtmlElement e) {
          for (final HtmlElement child in _Recording.elementsOf(e)) {
            final String tag = recording.tagOf(child);
            if (tag == 'td' || tag == 'th') {
              cells.add(child);
            } else if (tag != 'table') {
              collect(child);
            }
          }
        }

        // The table inside the accessibility wrapper, or the recorded
        // element itself where the file view draws the table bare; a table
        // nested in a cell holds cells of its own and is not read.
        collect(
          recording.tagOf(element) == 'table'
              ? element
              : _Recording.elementsOf(
                  element,
                ).firstWhere((HtmlElement e) => recording.tagOf(e) == 'table'),
        );
        final List<TableCellNode> engineCells = <TableCellNode>[
          ...node.headers,
          for (final List<TableCellNode> row in node.rows) ...row,
        ];
        if (cells.length != engineCells.length) {
          report.unpaired.add('$id $where: cells');
          return;
        }
        for (int i = 0; i < cells.length; i++) {
          _checkRole(
            directionRoleOfPart(
              DirectionPart.tableCell,
              rawTableCellDirection(engineCells[i]),
            ),
            cells[i],
            'cell',
          );
        }
      case DefinitionListNode():
        final List<HtmlElement> parts = _Recording.elementsOf(element);
        final List<(DirectionPart, HtmlDirection)> engineParts =
            <(DirectionPart, HtmlDirection)>[];
        for (final DefinitionGroup group in node.groups) {
          engineParts.add((
            DirectionPart.term,
            rawDefinitionTermDirection(group),
          ));
          final List<int>? directions = rawDefinitionDirections(group);
          for (int k = 0; k < group.definitions.length; k++) {
            engineParts.add((
              DirectionPart.definition,
              directions == null
                  ? HtmlDirection.none
                  : htmlDirectionOfCode(directions[k]),
            ));
          }
        }
        if (parts.length != engineParts.length) {
          report.unpaired.add('$id $where: dl parts');
          return;
        }
        for (int i = 0; i < parts.length; i++) {
          _checkRole(
            directionRoleOfPart(engineParts[i].$1, engineParts[i].$2),
            parts[i],
            recording.tagOf(parts[i]),
          );
        }
      default:
        break;
    }
  }
}

/// Every `file`-mode fixture of the GitHub corpus, paired block by block
/// with its recording.
_PairingReport _pairEveryFileFixture({Set<String>? only}) {
  final GithubCorpusManifest manifest = loadGithubCorpusManifest(
    repoPath('corpus/github/manifest.json'),
  );
  final _PairingReport report = _PairingReport();
  for (final GithubCorpusFixture fixture in manifest.fixtures) {
    if (fixture.mode != 'file' ||
        (only != null && !only.contains(fixture.id)) ||
        _treeExceptions.containsKey(fixture.id)) {
      continue;
    }
    final MarkdownOptions options = defaultOptionsForGithubFixture(fixture);
    final MarkdownDocument document = _engine.parse(
      File(repoPath(fixture.inputPath)).readAsStringSync(),
      options: options,
    );
    final _Recording recording = _Recording(
      File(repoPath(fixture.expectedPath)).readAsStringSync(),
    );
    report.recordings[fixture.id] = recording;
    _Pairing(fixture.id, recording, options, report).siblings(
      document.blocks,
      DirectionSlot.root,
      GithubBlockPlacement.topLevel,
      _Recording.elementsOf(recording.tree.root),
      'top level',
    );
  }
  return report;
}

void main() {
  group('githubFileViewWrappers and githubAutoDirectionTags', () {
    test('the wrapper table holds the captured wrappers and their marks', () {
      // Mutation: mark the snippet wrapper auto (the plain-fence row reads
      // auto).
      expect(
        <String>[
          for (final GithubFileViewWrapper w in githubFileViewWrappers)
            '${w.name} ${w.tag}.${w.className ?? '-'} ${w.mark.name} '
                '[${w.inner.map((GithubFileViewElement e) => '${e.tag}.${e.className ?? '-'} ${e.mark.name}').join(', ')}]',
        ],
        <String>[
          'heading div.markdown-heading auto []',
          'highlightedFence div.highlight auto []',
          'plainFence div.snippet-clipboard-content none []',
          'alert div.markdown-alert auto []',
          'table markdown-accessiblity-table.- none []',
          'enrichedFence section.js-render-needs-enrichment none '
              '[div.js-render-enrichment-target auto, '
              'div.render-plaintext-hidden auto]',
          'footnoteSection section.footnotes none '
              '[h2.sr-only auto, ol.- auto]',
          'fencedMath math-renderer.js-display-math none []',
        ],
      );
    });

    test('the auto tags are p, the six headings, ul, ol and div', () {
      // Mutation: add `li` to the set.
      expect(githubAutoDirectionTags, <String>{
        'p',
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
        'ul',
        'ol',
        'div',
      });
      expect(GithubDirectionMark.byTag.marksAuto('p'), isTrue);
      expect(GithubDirectionMark.byTag.marksAuto('li'), isFalse);
      expect(GithubDirectionMark.auto.marksAuto('section'), isTrue);
      expect(GithubDirectionMark.none.marksAuto('div'), isFalse);
    });
  });

  group('the source form of code and display math', () {
    test('display math records whether a math fence wrote it', () {
      // Mutation: drop `isFenced: true` at the math fence's raw block.
      MathBlockNode math(String source) => _first<MathBlockNode>(source);
      expect(rawMathBlockIsFenced(math(r'$$x$$')), isFalse);
      expect(rawMathBlockIsFenced(math('\$\$\nx\n\$\$\n')), isFalse);
      expect(rawMathBlockIsFenced(math('```math\nx\n```\n')), isTrue);
      expect(rawMathBlockIsFenced(math('~~~math\nx\n~~~\n')), isTrue);
      expect(
        rawMathBlockIsFenced(
          _first<MathBlockNode>(r'\[x\]', options: _defaults),
        ),
        isFalse,
      );
    });

    test('the two forms are unequal and the form survives a shift, an id '
        'rebind and an incremental edit', () {
      // Mutation: leave the form out of `MathBlockNode.==`; drop `fenced:`
      // in `shiftSpan`.
      final MathBlockNode fenced = _first<MathBlockNode>('```math\nx\n```\n');
      final MathBlockNode dollars = _first<MathBlockNode>(r'$$x$$');
      final MathBlockNode rebuilt = createFrozenMathBlockNode(
        blockId: fenced.blockId,
        latex: fenced.latex,
        span: fenced.span,
      );
      expect(rebuilt, isNot(fenced));
      expect(rebuilt.contentHash, isNot(fenced.contentHash));
      expect(rawMathBlockIsFenced(fenced.shiftSpan(4, 1)), isTrue);
      expect(rawMathBlockIsFenced(dollars.shiftSpan(4, 1)), isFalse);
      const String before = 'Intro.\n\n```math\nx\n```\n';
      final MarkdownDocument previous = _parse(before);
      final MarkdownDocument edited = _reparse(
        previous,
        'Intro edited.\n\n```math\nx\n```\n',
      );
      expect(rawMathBlockIsFenced(edited.blocks.last as MathBlockNode), isTrue);
      expect(edited.blocks.last, _parse(edited.source).blocks.last);
      final MarkdownDocument toDollars = _reparse(
        previous,
        'Intro.\n\n\$\$\nx\n\$\$\n',
      );
      expect(
        rawMathBlockIsFenced(toDollars.blocks.last as MathBlockNode),
        isFalse,
      );
    });

    test('a code block records whether an HTML pre holding no code element '
        'wrote it', () {
      // Mutation: write `barePre: true` for every converted `pre`; drop
      // `barePre:` in `shiftSpan`.
      final CodeBlockNode pre = _first<CodeBlockNode>('<pre>x</pre>\n');
      expect(rawCodeBlockIsBarePre(pre), isTrue);
      expect(rawCodeBlockIsBarePre(pre.shiftSpan(3, 1)), isTrue);
      expect(rawCodeBlockIsBarePre(_first<CodeBlockNode>('    x\n')), isFalse);
      expect(
        rawCodeBlockIsBarePre(
          _first<CodeBlockNode>('<pre><code>x</code></pre>\n'),
        ),
        isFalse,
      );
      expect(
        rawCodeBlockIsBarePre(_first<CodeBlockNode>('```\nx\n```\n')),
        isFalse,
      );
      expect(
        rawCodeBlockIsBarePre(
          _first<CodeBlockNode>('<pre>x</pre>\n', options: _defaults),
        ),
        isTrue,
      );
      final CodeBlockNode plain = createFrozenCodeBlockNode(
        blockId: pre.blockId,
        literal: pre.literal,
        span: pre.span,
      );
      expect(plain, isNot(pre));
      final MarkdownDocument edited = _reparse(
        _parse('Intro.\n\n<pre>x</pre>\n'),
        'Intro edited.\n\n<pre>x</pre>\n',
      );
      expect(
        rawCodeBlockIsBarePre(
          _blocksWhere(
                edited,
                (MarkdownBlockNode b) => b is CodeBlockNode,
              ).single
              as CodeBlockNode,
        ),
        isTrue,
      );
    });
  });

  group('githubDrawnElementOf', () {
    test('every block kind draws the documented element', () {
      // Mutations: drop the alert wrapper (an alert draws `blockquote`);
      // draw a Markdown definition list as the parse form's `dl`.
      // `githubDrawnElementOf` returns a non-null element by its type, so a
      // `null` for any kind does not compile.
      final List<(String, MarkdownBlockNode, String)>
      cases = <(String, MarkdownBlockNode, String)>[
        ('heading', _first<HeadingNode>('# H\n'), 'div auto heading'),
        ('paragraph', _first<ParagraphNode>('Text.\n'), 'p byTag -'),
        (
          'anonymous paragraph',
          createAnonymousParagraphNode(
            blockId: 'a',
            children: freezeFreshList(<MarkdownInlineNode>[
              const TextNode('x'),
            ]),
            span: const SourceSpan(
              startOffset: 0,
              endOffset: 1,
              startLine: 1,
              endLine: 1,
            ),
          ),
          'p byTag -',
        ),
        (
          'highlighted fence',
          _first<CodeBlockNode>('```dart\nx\n```\n'),
          'div auto highlightedFence',
        ),
        (
          'plain fence',
          _first<CodeBlockNode>('```text\nx\n```\n'),
          'div none plainFence',
        ),
        (
          'fence with no language',
          _first<CodeBlockNode>('```\nx\n```\n'),
          'div none plainFence',
        ),
        (
          'indented code',
          _first<CodeBlockNode>('    x\n'),
          'div none plainFence',
        ),
        (
          'diagram fence',
          _first<CodeBlockNode>('```mermaid\ngraph LR\n```\n'),
          'section none enrichedFence',
        ),
        ('HTML pre', _first<CodeBlockNode>('<pre>x</pre>\n'), 'pre byTag -'),
        (
          'HTML pre holding code',
          _first<CodeBlockNode>('<pre><code>x</code></pre>\n'),
          'div none plainFence',
        ),
        ('dollar math', _first<MathBlockNode>(r'$$x$$'), 'p byTag -'),
        (
          'math fence',
          _first<MathBlockNode>('```math\nx\n```\n'),
          'math-renderer none fencedMath',
        ),
        ('block quote', _first<BlockQuoteNode>('> q\n'), 'blockquote byTag -'),
        ('alert', _first<AlertNode>('> [!NOTE]\n> n\n'), 'div auto alert'),
        ('bullet list', _first<ListNode>('- a\n'), 'ul byTag -'),
        ('ordered list', _first<ListNode>('1. a\n'), 'ol byTag -'),
        ('task list', _first<ListNode>('- [ ] a\n'), 'ul none -'),
        (
          'ordered list holding a task item',
          _first<ListNode>('1. a\n2. [x] b\n'),
          'ol none -',
        ),
        ('list item', _first<ListItemNode>('- a\n'), 'li byTag -'),
        (
          'table',
          _first<TableNode>('| a |\n|---|\n| 1 |\n'),
          'markdown-accessiblity-table none table',
        ),
        (
          'HTML table',
          _first<TableNode>('<table><tr><td>x</td></tr></table>\n'),
          'markdown-accessiblity-table none table',
        ),
        ('thematic break', _first<ThematicBreakNode>('---\n'), 'hr byTag -'),
        (
          'details',
          _first<DetailsBlockNode>(
            '<details><summary>s</summary>b</details>\n',
          ),
          'details byTag -',
        ),
        (
          'figure',
          _first<FigureBlockNode>(
            '<figure>\n\n![a](a.png)\n\n<figcaption>c</figcaption>\n\n'
            '</figure>\n',
            options: _defaults,
          ),
          'figure byTag -',
        ),
        ('div', _first<AlignedBlockNode>('<div>x</div>\n'), 'div byTag -'),
        (
          'centred div with resolveHtml off',
          _first<AlignedBlockNode>('<center>x</center>\n', options: _defaults),
          'center byTag -',
        ),
        (
          'kept center',
          createFrozenAlignedBlockNode(
            blockId: 'c',
            alignment: TableAlignment.center,
            children: freezeFreshList(<MarkdownBlockNode>[
              _first<ParagraphNode>('x\n'),
            ]),
            anchorId: null,
            isCenterTag: true,
            scope: AlignedBlockScope.container,
            direction: HtmlDirection.none,
            span: _first<ParagraphNode>('x\n').span,
          ),
          'center byTag -',
        ),
        (
          'paragraph presented with dir',
          _first<AlignedBlockNode>('<p dir="rtl">x</p>\n'),
          'p byTag -',
        ),
        (
          'list presented with dir',
          _first<AlignedBlockNode>('<ul dir="rtl"><li>a</li></ul>\n'),
          'ul byTag -',
        ),
        (
          'pre presented with dir',
          _first<AlignedBlockNode>('<pre dir="auto">x</pre>\n'),
          'pre byTag -',
        ),
        (
          'heading group',
          _first<AlignedBlockNode>(
            '<h2 align="center">T<p>body</p></h2>\n',
            where: (AlignedBlockNode n) =>
                rawAlignedScope(n) == AlignedBlockScope.container,
          ),
          'div auto heading',
        ),
        (
          'Markdown definition list',
          _first<DefinitionListNode>(
            'Term\n: definition\n',
            options: _defaults,
          ),
          'p byTag -',
        ),
        (
          'HTML definition list',
          _first<DefinitionListNode>('<dl><dt>t</dt><dd>d</dd></dl>\n'),
          'dl byTag -',
        ),
        (
          'footnote section',
          _first<FootnoteSectionNode>('a[^1]\n\n[^1]: n\n'),
          'ol auto footnoteSection',
        ),
        (
          'footnote definition',
          _first<FootnoteDefinitionNode>('a[^1]\n\n[^1]: n\n'),
          'li byTag -',
        ),
        (
          'frontmatter',
          _first<FrontmatterNode>('---\ntitle: t\n---\n\nBody.\n'),
          'markdown-accessiblity-table none table',
        ),
        (
          'HTML block',
          _first<HtmlBlockNode>('<section>\nx\n</section>\n'),
          'section byTag -',
        ),
        (
          'HTML comment block',
          _first<HtmlBlockNode>('<!-- c -->\n'),
          '#text byTag -',
        ),
      ];
      final Set<Type> kinds = <Type>{};
      for (final (String what, MarkdownBlockNode node, String want) in cases) {
        final MarkdownOptions options =
            node is FigureBlockNode ||
                (node is DefinitionListNode &&
                    !rawDefinitionListFromHtml(node)) ||
                (node is AlignedBlockNode &&
                    rawAlignedScope(node) == AlignedBlockScope.div &&
                    rawAlignedIsCenterTag(node))
            ? _defaults
            : _github;
        expect(
          _describe(githubDrawnElementOf(node, options: options)),
          want,
          reason: what,
        );
        kinds.add(switch (node) {
          TableNode() => TableNode,
          _ => node.runtimeType,
        });
      }
      // One case for every block kind.
      expect(kinds, <Type>{
        HeadingNode,
        ParagraphNode,
        CodeBlockNode,
        MathBlockNode,
        BlockQuoteNode,
        AlertNode,
        ListNode,
        ListItemNode,
        TableNode,
        ThematicBreakNode,
        DetailsBlockNode,
        FigureBlockNode,
        AlignedBlockNode,
        DefinitionListNode,
        FootnoteSectionNode,
        FootnoteDefinitionNode,
        FrontmatterNode,
        HtmlBlockNode,
      });
    });

    test('a diagram fence follows the engine: a fence the options do not draw '
        'as a diagram is a highlighted fence', () {
      // Mutation: decide the enrichment wrapper by the language alone.
      final CodeBlockNode upper = _first<CodeBlockNode>(
        '```Mermaid\ngraph LR\n```\n',
      );
      expect(
        githubDrawnElementOf(upper, options: _github).wrapper,
        GithubFileViewWrapper.highlightedFence,
      );
      expect(
        githubDrawnElementOf(upper, options: _defaults).wrapper,
        GithubFileViewWrapper.enrichedFence,
      );
      expect(
        githubDrawnElementOf(
          _first<CodeBlockNode>('```geojson\n{}\n```\n'),
          options: _github,
        ).wrapper,
        GithubFileViewWrapper.highlightedFence,
      );
    });

    test('a Markdown table inside a quote, an alert, a list item or a '
        'footnote draws bare; a table at the top level, in a disclosure or '
        'written in HTML draws in the wrapper', () {
      // Mutations: draw every table in the wrapper; draw an HTML table
      // inside a list item bare; leave the alert out of `within`.
      const String table = '| A |\n|---|\n| 1 |\n';
      final List<(String, String, String)> cases = <(String, String, String)>[
        ('top level', table, 'markdown-accessiblity-table none table'),
        (
          'disclosure',
          '<details>\n<summary>s</summary>\n\n$table\n</details>\n',
          'markdown-accessiblity-table none table',
        ),
        ('quote', '> | A |\n> |---|\n> | 1 |\n', 'table byTag -'),
        (
          'alert',
          '> [!CAUTION]\n> Text.\n>\n> | A |\n> |---|\n> | 1 |\n',
          'table byTag -',
        ),
        ('list item', '- item\n\n  | A |\n  |---|\n  | 1 |\n', 'table byTag -'),
        (
          'quote in a disclosure',
          '<details>\n<summary>s</summary>\n\n> | A |\n> |---|\n> | 1 |\n'
              '\n</details>\n',
          'table byTag -',
        ),
        (
          'footnote',
          'Text[^n].\n\n[^n]: Note:\n\n    | A |\n    |---|\n    | 1 |\n',
          'table byTag -',
        ),
        (
          'HTML table in a list item',
          '- tight <table><tr><td>x</td></tr></table>\n',
          'markdown-accessiblity-table none table',
        ),
      ];
      for (final (String what, String source, String want) in cases) {
        final (:TableNode node, :GithubBlockPlacement placement) =
            _placedFirst<TableNode>(source);
        expect(
          _describe(
            githubDrawnElementOf(node, options: _github, placement: placement),
          ),
          want,
          reason: what,
        );
      }
    });

    test('a plain fence and indented code inside a footnote draw a bare pre; '
        'in a quote or a list item they draw in the snippet wrapper', () {
      // Mutations: draw a footnote's fence in the snippet wrapper; draw
      // every nested plain fence bare; draw a highlighted fence in a
      // footnote bare.
      final List<(String, String, String)> cases = <(String, String, String)>[
        (
          'footnote fence',
          'Text[^n].\n\n[^n]: Note:\n\n    ```text\n    code\n    ```\n',
          'pre byTag -',
        ),
        (
          'footnote indented code',
          'Text[^n].\n\n[^n]: Note:\n\n        code\n',
          'pre byTag -',
        ),
        (
          'footnote highlighted fence',
          'Text[^n].\n\n[^n]: Note:\n\n    ```dart\n    void f() {}\n    ```\n',
          'div auto highlightedFence',
        ),
        ('quote fence', '> ```text\n> code\n> ```\n', 'div none plainFence'),
        (
          'list item fence',
          '- item\n\n  ```text\n  code\n  ```\n',
          'div none plainFence',
        ),
      ];
      for (final (String what, String source, String want) in cases) {
        final (:CodeBlockNode node, :GithubBlockPlacement placement) =
            _placedFirst<CodeBlockNode>(source);
        expect(
          _describe(
            githubDrawnElementOf(node, options: _github, placement: placement),
          ),
          want,
          reason: what,
        );
      }
    });

    test('the mark of the drawn element is the same in every placement', () {
      // Mutation: mark the bare table or the bare pre `auto`.
      for (final String source in <String>[
        '| A |\n|---|\n| 1 |\n',
        '```text\ncode\n```\n',
        '    code\n',
        '```dart\nvoid f() {}\n```\n',
      ]) {
        final MarkdownBlockNode node = _first<MarkdownBlockNode>(
          source,
          where: (MarkdownBlockNode b) => b is TableNode || b is CodeBlockNode,
        );
        expect(
          <bool>{
            for (final GithubBlockPlacement p in GithubBlockPlacement.values)
              githubDrawnElementOf(
                node,
                options: _github,
                placement: p,
              ).marksAuto,
          },
          hasLength(1),
          reason: source,
        );
      }
    });

    test('equals the recorded outer element of every block of every file '
        'fixture', () {
      // Mutations: drop the alert wrapper; draw a plain fence in the
      // highlight wrapper; draw an HTML pre in the snippet wrapper.
      final _PairingReport report = _pairEveryFileFixture();
      expect(report.drawnMismatches, isEmpty);
      // The fixtures the role model rests on pair in full.
      final _PairingReport core = _pairEveryFileFixture(
        only: <String>{'rtl-dir-blocks', 'rtl-dir-pre-auto', 'fence-languages'},
      );
      expect(core.unpaired, isEmpty);
      expect(core.drawnMismatches, isEmpty);
      expect(
        report.paired.length,
        greaterThanOrEqualTo(_minimumPairedBlocks),
        reason: 'pairing coverage',
      );
    });
  });

  group('directionRoleOf over the recorded file view', () {
    test('the own blocks are exactly the elements GitHub marks dir="auto"', () {
      // Mutations: give `TableNode` own; treat an anonymous paragraph as a
      // `p`; give the footnote section parent; mark the snippet wrapper
      // auto.
      final _PairingReport report = _pairEveryFileFixture();
      expect(report.roleMismatches, isEmpty);
      final _PairingReport core = _pairEveryFileFixture(
        only: <String>{
          'rtl-dir-blocks',
          'rtl-dir-author',
          'rtl-dir-pre-auto',
          'fence-languages',
        },
      );
      expect(core.roleMismatches, isEmpty);
      expect(
        core.autoMarksMatched,
        greaterThanOrEqualTo(_minimumCoreAutoMarks),
      );
      // Every `dir="auto"` of the four recordings is a role's, save the
      // inner elements of the wrapper table's rows and the paragraph the
      // author fixture's recorded exception keeps inside its `rtl` div.
      final List<String> unaccounted = <String>[];
      for (final MapEntry<String, _Recording> entry
          in core.recordings.entries) {
        final _Recording recording = entry.value;
        void walk(HtmlElement element) {
          for (final HtmlElement child in _Recording.elementsOf(element)) {
            if (recording.attributeOf(child, 'dir')?.toLowerCase() == 'auto' &&
                !core.accounted.contains(child)) {
              final String? className = recording.attributeOf(child, 'class');
              unaccounted.add(
                '${entry.key} ${recording.tagOf(child)}'
                '${className == null ? '' : '.${className.split(' ').first}'}',
              );
            }
            walk(child);
          }
        }

        walk(recording.tree.root);
      }
      expect(
        unaccounted..sort(),
        <String>[
          for (int i = 0; i < 4; i++) ...<String>[
            'fence-languages div.js-render-enrichment-target',
            'fence-languages div.render-plaintext-hidden',
          ],
          'rtl-dir-blocks h2.sr-only',
        ]..sort(),
      );
      expect(
        report.rolesChecked,
        greaterThanOrEqualTo(_minimumRolesChecked),
        reason: 'role coverage',
      );
    });

    test(
      'the blocks of the rtl-dir-blocks fixture take the recorded roles',
      () {
        // Mutations: give the footnote section parent; give `TableNode` own;
        // mark the snippet wrapper auto.
        final MarkdownDocument blocks = _parse(
          readRepoFile('corpus/github/inputs/rtl-dir-blocks.md'),
        );
        final Map<String, String> roles = <String, String>{};
        for (final _Slotted s in _slotted(blocks)) {
          final String key = switch (s.node) {
            FootnoteSectionNode() => 'footnotes',
            TableNode() => 'table',
            BlockQuoteNode() => 'quote',
            ListNode() => 'ol',
            final CodeBlockNode c => 'fence ${c.language ?? '-'}',
            _ => '',
          };
          if (key.isNotEmpty) {
            roles[key] = directionRoleOf(
              s.node,
              s.slot,
              options: _github,
            ).toString();
          }
        }
        expect(roles, <String, String>{
          'footnotes': 'own',
          'table': 'parent',
          'quote': 'parent',
          'ol': 'own',
          'fence -': 'parent',
          'fence dart': 'own',
        });
      },
    );
  });

  group('bare paragraphs', () {
    test(
      'a paragraph is bare exactly when the export writes no <p> for it',
      () {
        // Mutation: derive "bare" from `ListNode.tight` in place of
        // `isItemTight`.
        for (final String source in <String>[
          '- a\n- b\n',
          '- a\n\n- b\n',
          '<ul>\n<li>a</li>\n<li><p>b</p></li>\n<li>c</li>\n</ul>\n',
          'Text.\n',
          '<div>bare text</div>\n',
          '> q\n',
        ]) {
          final MarkdownDocument document = _parse(source);
          final List<_Slotted> paragraphs = _slotted(
            document,
          ).where((_Slotted s) => s.node is ParagraphNode).toList();
          expect(paragraphs, isNotEmpty, reason: source);
          final String html = _engine.renderToHtml(source, options: _github);
          final int written = RegExp('<p>').allMatches(html).length;
          int own = 0;
          for (final _Slotted s in paragraphs) {
            final DirectionRole role = directionRoleOf(
              s.node,
              s.slot,
              options: _github,
            );
            expect(
              role,
              anyOf(DirectionRole.own, DirectionRole.parent),
              reason: source,
            );
            if (role == DirectionRole.own) {
              own++;
            }
          }
          expect(own, written, reason: source);
        }
        // The HTML list with one loose item among tight ones: only the loose
        // item's paragraph draws a `p`.
        final MarkdownDocument mixed = _parse(
          '<ul>\n<li>a</li>\n<li><p>b</p></li>\n<li>c</li>\n</ul>\n',
        );
        expect(
          <String>[
            for (final _Slotted s in _slotted(mixed))
              if (s.node is ParagraphNode)
                '${s.node.toPlainText()} '
                    '${directionRoleOf(s.node, s.slot, options: _github)}',
          ],
          <String>['a parent', 'b own', 'c parent'],
        );
      },
    );

    test(r'$$ display math is bare in a tight item, as its paragraph is', () {
      // Mutation: leave display math out of the bare rule.
      expect(
        _roleOfFirst<MathBlockNode>('- a\n- \$\$x\$\$\n'),
        DirectionRole.parent,
      );
      expect(
        _roleOfFirst<MathBlockNode>('- a\n\n- \$\$x\$\$\n'),
        DirectionRole.own,
      );
      // An HTML list's items are tight one by one: the formula sits in a
      // tight item of a list that is not tight as a whole. Mutation: derive
      // "bare" from `ListNode.tight` in place of `isItemTight`.
      expect(
        _roleOfFirst<MathBlockNode>(
          '<ul>\n<li>\$\$x\$\$</li>\n<li><p>b</p></li>\n</ul>\n',
        ),
        DirectionRole.parent,
      );
      // A formula alone in a Markdown definition is bare, as a paragraph
      // there is. Mutation: leave the definition group out of display
      // math's bare rule.
      expect(
        _roleOfFirst<MathBlockNode>('Term\n: \$\$x\$\$\n', options: _defaults),
        DirectionRole.parent,
      );
    });
  });

  group('task lists', () {
    test('a list holding a task item takes its parent\'s direction, and '
        'every other list its own', () {
      // GitHub's file view writes a list holding a task item as
      // `<ul class="contains-task-list">` with no `dir`, and every other
      // list `dir="auto"`. Mutations: drop the task check from the list's
      // drawn element (the task lists red); read only the first item (the
      // list whose task item comes second red).
      expect(
        _roleOfFirst<ListNode>('- [ ] a\n- [x] b\n'),
        DirectionRole.parent,
      );
      expect(_roleOfFirst<ListNode>('- a\n\n- [ ] b\n'), DirectionRole.parent);
      expect(_roleOfFirst<ListNode>('- a\n- b\n'), DirectionRole.own);
      // The nested list holds no task item of its own: its mark is its tag's.
      final List<ListNode> lists = _blocksWhere(
        _parse('- [ ] a\n  - b\n'),
        (MarkdownBlockNode b) => b is ListNode,
      ).cast<ListNode>();
      expect(lists, hasLength(2));
      expect(
        githubDrawnElementOf(lists.last, options: _github).marksAuto,
        isTrue,
      );
      expect(
        githubDrawnElementOf(lists.first, options: _github).marksAuto,
        isFalse,
      );
    });
  });

  group('display math roles', () {
    test(r'$$ math has its own direction and a math fence takes its '
        "parent's", () {
      // Mutation: give every display math block the same role.
      expect(_roleOfFirst<MathBlockNode>(r'$$x$$'), DirectionRole.own);
      expect(
        _roleOfFirst<MathBlockNode>('```math\nx\n```\n'),
        DirectionRole.parent,
      );
    });
  });

  group('explicit roles', () {
    test('a distributed span with dir over a paragraph makes it explicit', () {
      // Mutation: the role ignores `HtmlInheritedContext`.
      expect(
        _roleOfFirst<ParagraphNode>(
          '<div><span dir="rtl"><p>para</p></span></div>\n',
        ),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      // The innermost wrapper wins.
      expect(
        _roleOfFirst<ParagraphNode>(
          '<div><span dir="ltr"><b dir="rtl"><p>x</p></b></span></div>\n',
        ),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
    });

    test('a dir wrapper around the paragraph is nearer than a distributed '
        'span around the wrapper', () {
      // Mutation: read the distributed inline wrapper before
      // `slot.presented`.
      const String source =
          '<div><span dir="ltr"><p dir="rtl">x</p></span></div>\n';
      final ParagraphNode paragraph = _first<ParagraphNode>(source);
      expect(
        htmlInheritedContextOf(
          paragraph,
        )?.wrappers.map((HtmlWrapperEntry w) => w.direction),
        <HtmlDirection>[HtmlDirection.ltr],
      );
      expect(
        _roleOfFirst<ParagraphNode>(source),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
    });

    test('(G) a paragraph under its dir wrapper is explicit; a wrapper with '
        'no dir is transparent', () {
      // Mutation: read `presented` only from the node's own home.
      expect(
        _roleOfFirst<ParagraphNode>('<p dir="rtl">x</p>\n'),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      expect(
        _roleOfFirst<AlignedBlockNode>('<p dir="rtl">x</p>\n'),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      expect(
        _roleOfFirst<AlignedBlockNode>('<p align="center">x</p>\n'),
        DirectionRole.transparent,
      );
      expect(
        _roleOfFirst<ParagraphNode>('<p align="center">x</p>\n'),
        DirectionRole.own,
      );
      // Its own home wins over the wrapper's slot.
      final AlignedBlockNode div = _first<AlignedBlockNode>(
        '<div dir="ltr">x</div>\n',
      );
      expect(
        directionRoleOf(
          div,
          const DirectionSlot(presented: HtmlDirection.rtl),
          options: _github,
        ),
        DirectionRole.explicit(HtmlDirection.ltr),
      );
    });

    test('(G) a cell under a row group with dir and a definition group in a '
        'div with dir are explicit', () {
      // Mutation: ignore `slot.scoped`.
      final TableNode table = _first<TableNode>(
        '<table><tbody dir="rtl"><tr><td>x</td></tr></tbody></table>\n',
      );
      final Int32List scopes = rawTableRowScopes(table)!;
      expect(scopes, <int>[0, 1, HtmlDirection.rtl.index]);
      final TableCellNode cell = table.rows.first.single;
      expect(rawTableCellDirection(cell), HtmlDirection.none);
      expect(
        directionRoleOfPart(
          DirectionPart.tableCell,
          rawTableCellDirection(cell),
          slot: DirectionSlot(scoped: htmlDirectionOfCode(scopes[2])),
        ),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      expect(
        directionRoleOfPart(DirectionPart.tableCell, HtmlDirection.none),
        DirectionRole.parent,
      );
      final DefinitionListNode list = _first<DefinitionListNode>(
        '<dl><div dir="rtl"><dt>t</dt><dd>d</dd></div></dl>\n',
      );
      final Int32List divScopes = rawDefinitionListDivScopes(list)!;
      expect(divScopes, <int>[0, 1, HtmlDirection.rtl.index]);
      final DirectionSlot covered = DirectionSlot(
        scoped: htmlDirectionOfCode(divScopes[2]),
      );
      expect(
        directionRoleOfPart(
          DirectionPart.term,
          rawDefinitionTermDirection(list.groups.single),
          slot: covered,
        ),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      expect(
        directionRoleOfPart(
          DirectionPart.definition,
          HtmlDirection.none,
          slot: covered,
        ),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
    });

    test("a part's own dir wins over the direction scope that covers it", () {
      // Mutation: read `slot.scoped` before the part's own home.
      final TableNode table = _first<TableNode>(
        '<table><tbody dir="rtl"><tr><td dir="ltr">x</td></tr></tbody>'
        '</table>\n',
      );
      final Int32List scopes = rawTableRowScopes(table)!;
      expect(scopes, <int>[0, 1, HtmlDirection.rtl.index]);
      final TableCellNode cell = table.rows.first.single;
      expect(rawTableCellDirection(cell), HtmlDirection.ltr);
      expect(
        directionRoleOfPart(
          DirectionPart.tableCell,
          rawTableCellDirection(cell),
          slot: DirectionSlot(scoped: htmlDirectionOfCode(scopes[2])),
        ),
        DirectionRole.explicit(HtmlDirection.ltr),
      );
      final DefinitionListNode list = _first<DefinitionListNode>(
        '<dl><div dir="rtl"><dt dir="ltr">t</dt><dd>d</dd></div></dl>\n',
      );
      final Int32List divScopes = rawDefinitionListDivScopes(list)!;
      expect(divScopes, <int>[0, 1, HtmlDirection.rtl.index]);
      expect(rawDefinitionTermDirection(list.groups.single), HtmlDirection.ltr);
      expect(
        directionRoleOfPart(
          DirectionPart.term,
          rawDefinitionTermDirection(list.groups.single),
          slot: DirectionSlot(scoped: htmlDirectionOfCode(divScopes[2])),
        ),
        DirectionRole.explicit(HtmlDirection.ltr),
      );
    });

    test('a direction scope covers parts only: a block inside a covered part '
        'keeps its own role', () {
      // Mutation: read `slot.scoped` for a block.
      const DirectionSlot covered = DirectionSlot(scoped: HtmlDirection.rtl);
      // An author-written `p` inside a cell or a definition: GitHub marks it
      // `dir="auto"` whatever the row group or `div` around its part says.
      final ParagraphNode paragraph = _first<ParagraphNode>('<p>x</p>\n');
      expect(isAnonymousParagraph(paragraph), isFalse);
      expect(
        directionRoleOf(paragraph, covered, options: _github),
        DirectionRole.own,
      );
      // Text written straight into the part draws no element of its own and
      // takes the part's direction, which the scope sets.
      final ParagraphNode bare = _first<ParagraphNode>('<div>bare</div>\n');
      expect(isAnonymousParagraph(bare), isTrue);
      expect(
        directionRoleOf(bare, covered, options: _github),
        DirectionRole.parent,
      );
    });

    test('a part with its own dir is explicit, and otherwise takes its '
        "parent's, except an alert title", () {
      // Mutation: give a list item `own`.
      for (final DirectionPart part in DirectionPart.values) {
        expect(
          directionRoleOfPart(part, HtmlDirection.ltr),
          DirectionRole.explicit(HtmlDirection.ltr),
          reason: part.name,
        );
        expect(
          directionRoleOfPart(part, HtmlDirection.none),
          part == DirectionPart.alertTitle ||
                  part == DirectionPart.definitionGroup
              ? DirectionRole.own
              : DirectionRole.parent,
          reason: part.name,
        );
      }
      expect(
        _roleOfFirst<ListItemNode>('<ul><li dir="rtl">a</li></ul>\n'),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      expect(_roleOfFirst<ListItemNode>('- a\n'), DirectionRole.parent);
    });
  });

  group('Markdown definition lists', () {
    test('a Markdown definition group is one own unit and its paragraph is '
        'bare', () {
      // Mutation: give the Markdown definition list parent.
      const String source = 'Term\n: definition\n';
      expect(
        _roleOfFirst<DefinitionListNode>(source, options: _defaults),
        DirectionRole.transparent,
      );
      expect(
        directionRoleOfPart(DirectionPart.definitionGroup, HtmlDirection.none),
        DirectionRole.own,
      );
      expect(
        _roleOfFirst<ParagraphNode>(source, options: _defaults),
        DirectionRole.parent,
      );
      expect(
        _roleOfFirst<DefinitionListNode>('<dl><dt>t</dt><dd>d</dd></dl>\n'),
        DirectionRole.parent,
      );
    });
  });
}

/// The fewest block pairs the corpus walk makes, so a change that stops
/// pairing most fixtures fails rather than checking nothing.
const int _minimumPairedBlocks = 650;

/// The fewest roles the corpus walk checks against a recorded `dir`.
const int _minimumRolesChecked = 1100;

/// The fewest `dir="auto"` marks of the four role fixtures that `own`
/// blocks stand for.
const int _minimumCoreAutoMarks = 40;
