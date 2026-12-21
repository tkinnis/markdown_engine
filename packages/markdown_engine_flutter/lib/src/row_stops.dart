import 'dart:typed_data' show Uint8List;

import 'package:flutter/rendering.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart' show htmlInheritedContextOf;

import 'block_renderer.dart' show containerNestsDeeply;
import 'container_rows.dart' show MarkdownRowDescriptor;
import 'delegates.dart';
import 'inline_renderer.dart'
    show unlinkedImageMayDrawStop, unlinkedPictureMayDrawStop;

/// The rows of a sliver that builds its rows only near the viewport, as a
/// scrolling view's Tab reads them to reach the focus stops of rows not
/// built yet.
abstract interface class MarkdownStopRows {
  /// The sliver the rows lay out in, or `null` while it has none laid out.
  RenderSliver? get stopRowsSliver;

  /// The number of rows.
  int get stopRowCount;

  /// Whether [row] may hold a focus stop, read from the document and the
  /// view's settings: `false` for a row whose blocks draw no control, link
  /// or scrolling box, and for a row the view has built at its present
  /// width and found without a stop ([recordNoStop]).
  bool rowMayHoldStop(int row);

  /// Records that [row], built at the view's present width, draws no stop,
  /// so [rowMayHoldStop] answers `false` for it until that width or the
  /// rows change.
  void recordNoStop(int row);

  /// The row that draws [object], or `null` when no row of this sliver
  /// draws it.
  int? rowDrawing(RenderObject object);

  /// The laid-out boxes of the rows, first to last, with their rows.
  List<({int row, RenderBox box})> get laidOutRows;
}

/// The settings of a view that decide whether an image, inline math or an
/// abbreviation draws a focus stop, which the document alone does not say.
final class RowStopSettings {
  /// Creates the settings of a view that draws with [delegates] (the
  /// document's image policy bound), [urlPolicy] and [remoteImagesApproved],
  /// for a document parsed under [documentOptions].
  const RowStopSettings({
    required this.delegates,
    required this.urlPolicy,
    required this.remoteImagesApproved,
    this.documentOptions,
  });

  /// The builders and image policy the view draws with.
  final MarkdownBuilderDelegates delegates;

  /// The URL policy the view draws with.
  final MarkdownUrlPolicy urlPolicy;

  /// Whether the view draws remote images without asking.
  final bool remoteImagesApproved;

  /// The options of the document the view draws.
  final MarkdownOptions? documentOptions;
}

/// Whether the blocks [row] builds, or the containers it draws a part of,
/// may draw a focus stop in a view with [settings].
///
/// A row is free of stops only when every block it builds is a paragraph, a
/// heading or a thematic break whose text draws no link, footnote reference
/// or control (see [blockMayHoldStop]), or a block quote, list or list item
/// holding only such blocks and nested too shallowly to scroll sideways, and
/// no block carries an omission notice or sits inside HTML elements; every
/// other block may draw a control.
bool rowBlocksMayHoldStop(MarkdownRowDescriptor row, RowStopSettings settings) {
  if (row.trailingNotices.isNotEmpty) {
    return true;
  }
  final List<MarkdownBlockNode> path = row.path;
  for (int i = 0; i < path.length - 1; i++) {
    final MarkdownBlockNode ancestor = path[i];
    if (!_isPlainContainer(ancestor) || _carriesExtras(ancestor)) {
      return true;
    }
  }
  if (path.length > 1 && _nestsDeeply(path.first, settings)) {
    return true;
  }
  for (final MarkdownBlockNode block in row.blocks) {
    if (blockMayHoldStop(block, settings)) {
      return true;
    }
  }
  return false;
}

/// Whether [block] may draw a focus stop in a view with [settings], as
/// [rowBlocksMayHoldStop] reads a block.
///
/// In text, a link and a footnote reference are stops. An image outside a
/// link is one only when a builder of the view draws it or it waits behind
/// the Load remote images button, inline math and an abbreviation only when
/// a builder of the view draws them, and the inline HTML left after parsing
/// (formatting, quotes, scripts, abbreviations and anchor targets) only as
/// an abbreviation a builder draws.
bool blockMayHoldStop(MarkdownBlockNode block, RowStopSettings settings) =>
    _nestsDeeply(block, settings) || _blockMayHoldStop(block, settings);

bool _blockMayHoldStop(MarkdownBlockNode block, RowStopSettings settings) {
  if (_carriesExtras(block)) {
    return true;
  }
  switch (block) {
    case ParagraphNode():
      return _inlinesMayHoldStop(block.children, settings);
    case HeadingNode():
      return _inlinesMayHoldStop(block.children, settings);
    case ThematicBreakNode():
      return false;
    case BlockQuoteNode():
      return _blocksMayHoldStop(block.children, settings);
    case ListNode():
      return _blocksMayHoldStop(block.items, settings);
    case ListItemNode():
      return _blocksMayHoldStop(block.children, settings);
    default:
      return true;
  }
}

/// Whether [block] is a container nested deeply enough that its layout
/// decides whether a part of it scrolls sideways.
bool _nestsDeeply(MarkdownBlockNode block, RowStopSettings settings) =>
    _isPlainContainer(block) &&
    containerNestsDeeply(block, fallbackOptions: settings.documentOptions);

/// Whether [block] draws only its children around a bullet, a number or a
/// bar, so a row of its children draws nothing of its own that takes focus.
bool _isPlainContainer(MarkdownBlockNode block) =>
    block is ListNode || block is ListItemNode || block is BlockQuoteNode;

/// Whether [block] carries an omission notice or the context of HTML
/// elements around it, either of which may draw a control or a link.
bool _carriesExtras(MarkdownBlockNode block) =>
    block.omissions.isNotEmpty || htmlInheritedContextOf(block) != null;

bool _blocksMayHoldStop(
  List<MarkdownBlockNode> blocks,
  RowStopSettings settings,
) {
  for (final MarkdownBlockNode block in blocks) {
    if (_blockMayHoldStop(block, settings)) {
      return true;
    }
  }
  return false;
}

bool _inlinesMayHoldStop(
  List<MarkdownInlineNode> inlines,
  RowStopSettings settings,
) {
  final MarkdownBuilderDelegates delegates = settings.delegates;
  for (final MarkdownInlineNode inline in inlines) {
    final bool may = switch (inline) {
      TextNode() ||
      SoftBreakNode() ||
      HardBreakNode() ||
      CodeSpanNode() ||
      InlineBreakNode() => false,
      LinkNode() || FootnoteRefNode() => true,
      ImageNode() => unlinkedImageMayDrawStop(
        inline,
        delegates: delegates,
        urlPolicy: settings.urlPolicy,
        remoteImagesApproved: settings.remoteImagesApproved,
      ),
      PictureInlineNode() => unlinkedPictureMayDrawStop(
        inline,
        delegates: delegates,
        urlPolicy: settings.urlPolicy,
        remoteImagesApproved: settings.remoteImagesApproved,
      ),
      MathInlineNode() => delegates.mathInlineBuilder != null,
      RawHtmlInlineNode() => delegates.abbrBuilder != null,
      AbbrInlineNode() =>
        delegates.abbrBuilder != null ||
            _inlinesMayHoldStop(inline.children, settings),
      AnchorInlineNode() => _inlinesMayHoldStop(inline.children, settings),
      EmphasisNode() => _inlinesMayHoldStop(inline.children, settings),
      StrongNode() => _inlinesMayHoldStop(inline.children, settings),
      StrikethroughNode() => _inlinesMayHoldStop(inline.children, settings),
      HighlightNode() => _inlinesMayHoldStop(inline.children, settings),
      SubscriptNode() => _inlinesMayHoldStop(inline.children, settings),
      SuperscriptNode() => _inlinesMayHoldStop(inline.children, settings),
      KbdInlineNode() => _inlinesMayHoldStop(inline.children, settings),
    };
    if (may) {
      return true;
    }
  }
  return false;
}

/// The answers of [rowBlocksMayHoldStop] for the rows of one row list under
/// one [RowStopSettings], each read once when first asked, and the rows
/// built at one width and found without a stop.
final class RowStopBook {
  /// An answer not read yet.
  static const int _unread = 0;

  /// The document and settings say the row holds no stop.
  static const int _none = 1;

  /// The document and settings say the row may hold a stop.
  static const int _may = 2;

  /// The row may hold a stop, and built at [_builtWidth] it held none.
  static const int _builtNone = 3;

  Uint8List _answers = Uint8List(0);
  Object? _rows;
  Object? _settings;
  double? _builtWidth;

  /// Whether [row] of the rows [rows] (the identity of the list the rows
  /// come from), drawn under [settings] at [width], may hold a stop; [read]
  /// answers for a row not read yet.
  bool mayHoldStop(
    Object rows,
    Object settings,
    int rowCount,
    int row,
    double width,
    bool Function(int row) read,
  ) {
    _sync(rows, settings, rowCount, width);
    final int known = _answers[row];
    if (known != _unread) {
      return known == _may;
    }
    final bool may = read(row);
    _answers[row] = may ? _may : _none;
    return may;
  }

  /// Records that [row], built at [width], holds no stop.
  void recordNoStop(
    Object rows,
    Object settings,
    int rowCount,
    int row,
    double width,
  ) {
    _sync(rows, settings, rowCount, width);
    if (_answers[row] != _none) {
      _answers[row] = _builtNone;
      _builtWidth = width;
    }
  }

  void _sync(Object rows, Object settings, int rowCount, double width) {
    if (!identical(rows, _rows) ||
        !identical(settings, _settings) ||
        _answers.length != rowCount) {
      _rows = rows;
      _settings = settings;
      _answers = Uint8List(rowCount);
      _builtWidth = null;
      return;
    }
    final double? built = _builtWidth;
    if (built != null && built != width) {
      // A row built at another width may scroll sideways at this one.
      for (int i = 0; i < _answers.length; i++) {
        if (_answers[i] == _builtNone) {
          _answers[i] = _may;
        }
      }
      _builtWidth = null;
    }
  }

  /// Forgets every answer.
  void clear() {
    _rows = null;
    _settings = null;
    _builtWidth = null;
    _answers = Uint8List(0);
  }
}
