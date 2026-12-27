import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        BoxParentData,
        RenderObjectWithChildMixin,
        RenderProxyBox,
        SemanticsConfiguration;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show rawAnchorHasExplicitId, rawLinkAnchorId, rawLinkAnchorName;
// ignore: implementation_imports
import 'package:markdown_engine/src/block_direction.dart'
    show
        DirectionScopeCloses,
        HtmlDirection,
        InlineDirectionScope,
        InlineDirectionScopeKind,
        directionScopeCloses,
        inlineDirectionScopeOfToken;
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart'
    show AtomKind, DrawnInline, atomKindOf, classify, inlinesDrawLine;
// ignore: implementation_imports
import 'package:markdown_engine/src/entities.dart' show decodeRawHtmlEntities;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart'
    show MarkdownFloatSide, floatSideOf;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlTokenProfile, htmlImgAlignOf, htmlTokenProfileFor;
// ignore: implementation_imports
import 'package:markdown_engine/src/raw_inline_directive.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/security.dart'
    show SrcsetCandidate, githubAuthorIdOf, parseSrcsetCandidates;
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode_bidi.dart'
    show
        firstStrongDirection,
        neutralContextDirection,
        neutralContextEuropeanNumber;

import 'block_direction.dart' show firstStrongDirectionIn, scopeFirstStrong;
import 'built_in_math.dart';
import 'controller.dart';
import 'delegates.dart';
import 'design_values.dart';
import 'fast_text.dart';
import 'flow_transparent.dart' show MarkdownFlowTransparent;
import 'image_sizing.dart';
import 'inline_controls.dart'
    show
        InlineControlFocusState,
        InlineControlKind,
        InlineControlScope,
        InlineRunTables,
        InlineRunTablesBuilder,
        MarkdownLinkFocus,
        MarkdownTitleTooltip;
import 'link_resolver.dart';
import 'rendered_alignment.dart' show MarkdownAtomKey;
import 'row_repaint.dart'
    show
        MarkdownInlineBlockBox,
        markdownDryLastBaselineOf,
        markdownLastBaselineOf,
        markdownLeastWidthOf;
import 'theme.dart';

/// Package-internal keyboard- and pointer-accessible interactive wrapper used
/// for Markdown controls (code copy, `<details>`, footnote links, image ask).
final class MarkdownInteractiveAction extends StatefulWidget {
  /// Creates a [MarkdownInteractiveAction].
  const MarkdownInteractiveAction({
    super.key,
    required this.onActivate,
    required this.semanticLabel,
    required this.focusBorderColor,
    required this.child,
    this.expanded,
    this.borderRadius,
    this.focusBorderRadius = 4.0,
    this.focusBorderWidth = 1.5,
    this.isButton = true,
    this.isLink = false,
    this.skipTraversal = false,
    this.focusNode,
  });

  /// Callback invoked on tap, keyboard Enter/Space, or semantic activation.
  final VoidCallback? onActivate;

  /// Accessible label announced by screen readers.
  final String semanticLabel;

  /// Border color used when keyboard focus highlight is active.
  final Color focusBorderColor;

  /// Visual content rendered inside the interactive target.
  final Widget child;

  /// Optional expanded state for toggle controls like `<details>`.
  final bool? expanded;

  /// Optional border radius for the keyboard focus indicator.
  final BorderRadiusGeometry? borderRadius;

  /// Default circular corner radius when [borderRadius] is `null`.
  final double focusBorderRadius;

  /// Border width of the keyboard focus indicator.
  final double focusBorderWidth;

  /// Whether to expose `Semantics(button: true)`.
  final bool isButton;

  /// Whether to expose `Semantics(link: true)`.
  final bool isLink;

  /// Whether keyboard focus traversal skips this action while keeping pointer
  /// and semantic activation available.
  final bool skipTraversal;

  /// Optional caller-owned [FocusNode] for retaining focus identity across
  /// rebuilds or modal transitions; when `null`, this widget owns its node.
  final FocusNode? focusNode;

  @override
  State<MarkdownInteractiveAction> createState() =>
      _MarkdownInteractiveActionState();
}

final class _MarkdownInteractiveActionState
    extends State<MarkdownInteractiveAction> {
  static const Map<ShortcutActivator, Intent> _shortcuts =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      };

  bool _isFocusHighlighted = false;
  FocusNode? _ownedFocusNode;

  FocusNode get _effectiveFocusNode => widget.focusNode ?? _ownedFocusNode!;

  @override
  void initState() {
    super.initState();
    if (widget.focusNode == null) {
      _ownedFocusNode = FocusNode(skipTraversal: widget.skipTraversal);
    } else {
      widget.focusNode!.skipTraversal = widget.skipTraversal;
    }
  }

  @override
  void didUpdateWidget(covariant MarkdownInteractiveAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      if (oldWidget.focusNode == null) {
        _ownedFocusNode?.dispose();
        _ownedFocusNode = null;
      }
      if (widget.focusNode == null) {
        _ownedFocusNode = FocusNode(skipTraversal: widget.skipTraversal);
      } else {
        widget.focusNode!.skipTraversal = widget.skipTraversal;
      }
    } else if (oldWidget.skipTraversal != widget.skipTraversal) {
      _effectiveFocusNode.skipTraversal = widget.skipTraversal;
    }
  }

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final VoidCallback? onActivate = widget.onActivate;
    return Semantics(
      container: true,
      button: widget.isButton ? true : null,
      link: widget.isLink ? true : null,
      enabled: onActivate != null,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        focusNode: _effectiveFocusNode,
        enabled: onActivate != null,
        mouseCursor: onActivate != null
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        shortcuts: _shortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent _) {
              onActivate?.call();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (bool focused) {
          if (_isFocusHighlighted != focused) {
            setState(() {
              _isFocusHighlighted = focused;
            });
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onActivate,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: _isFocusHighlighted
                ? MarkdownLinkFocus.ringDecoration(
                    color: widget.focusBorderColor,
                    width: widget.focusBorderWidth,
                    radius: widget.focusBorderRadius,
                    borderRadius: widget.borderRadius,
                  )
                : const BoxDecoration(),
            child: onActivate != null
                ? DefaultSelectionStyle.merge(
                    mouseCursor: SystemMouseCursors.click,
                    child: ExcludeSemantics(child: widget.child),
                  )
                : ExcludeSemantics(child: widget.child),
          ),
        ),
      ),
    );
  }
}

/// The live link around the inline widget being built: its [LinkNode], its
/// destination as written (trimmed), its parsed address, its activation,
/// `null` when the link has no action, whether it lies inside a block link
/// target, and whether the paragraph's text run holds the link's focus.
///
/// Every widget built inside the link shares one instance, so the link's
/// [text] is built once for all of them. Two links with the same seven fields
/// are equal, which lets a semantics node handed an equal link skip its
/// update.
final class _EnclosingLink {
  _EnclosingLink({
    required this.node,
    required this.destination,
    required this.url,
    required this.onTap,
    required this.insideBlockLinkTarget,
  });

  final LinkNode node;
  final String destination;
  final Uri? url;
  final VoidCallback? onTap;

  /// Whether the link is drawn inside a block link target, whose focus node
  /// is the one Tab stop of the HTML `<a>` the link copies: the link records
  /// no control, and the widgets inside it take no focus of their own
  /// ([_LinkNodeMode.inRunLink]), the held-back card's title included.
  final bool insideBlockLinkTarget;

  /// Whether the link is an [InlineControlKind.link] control of the
  /// paragraph's text run, which is then the link's one Tab stop: a live
  /// link whose content is not exactly one inline widget.
  ///
  /// It is set once the link's spans are built, before any widget inside the
  /// link builds. The widgets inside such a link take no focus of their own
  /// ([_LinkNodeMode.inRunLink]), except the engine's held-back card, which
  /// is a stop of its own between the link's pieces.
  late final bool inTextRun;

  /// Whether the paragraph's text run carries the link's title (a browser
  /// shows a link's `title` on hover, with or without an action): on the
  /// link's control when [inTextRun], and otherwise as a titled range over
  /// the link's content when the content is not exactly one inline widget or
  /// the link lies inside a block link target. A titled link whose run does
  /// not carry its title shows it on the link node of each inline widget
  /// inside it.
  ///
  /// It is set with [inTextRun], before any widget inside the link builds.
  late final bool titleInRun;

  /// Whether the link node of an inline widget inside the link shows the
  /// link's title: the link has one and the run does not carry it.
  bool get widgetShowsTitle => !titleInRun && (node.title?.isNotEmpty ?? false);

  /// Whether the widgets inside the link take no focus of their own: the
  /// text run or a block link target holds the link's one Tab stop.
  bool get focusHeldOutside => inTextRun || insideBlockLinkTarget;

  /// The plain text of the link's content less its footnote references,
  /// which are nodes of their own, with whitespace runs read as one space
  /// and the ends trimmed.
  ///
  /// It is built from the link's children on its first read and kept, so
  /// each empty-alt image inside the link reads it without walking the link
  /// again.
  late final String text = _buildLinkText(node.children);

  @override
  bool operator ==(Object other) =>
      other is _EnclosingLink &&
      other.node == node &&
      other.destination == destination &&
      other.url == url &&
      other.onTap == onTap &&
      other.insideBlockLinkTarget == insideBlockLinkTarget &&
      other.inTextRun == inTextRun &&
      other.titleInRun == titleInRun;

  @override
  int get hashCode => Object.hash(
    node,
    destination,
    url,
    onTap,
    insideBlockLinkTarget,
    inTextRun,
    titleInRun,
  );
}

int _debugLinkTextBuilds = 0;

/// Number of times the text of a link around an inline widget was built
/// from the link's children, in assert-enabled builds since the most recent
/// [debugResetLinkTextBuilds] call.
@visibleForTesting
int get debugLinkTextBuilds => _debugLinkTextBuilds;

/// Resets [debugLinkTextBuilds] to `0`.
@visibleForTesting
void debugResetLinkTextBuilds() {
  _debugLinkTextBuilds = 0;
}

/// How the semantics node of a link around an inline widget is formed.
enum _LinkNodeMode {
  /// The link is one node holding everything below it: the content's labels
  /// name it, and the content's flags and focus join it. The mode of every
  /// linked widget other than a held-back remote image card.
  merged,

  /// The link's semantics contribute nothing here: the content draws the
  /// link's node itself, with a control beside it. Only the engine's
  /// held-back card that is its link's outermost widget.
  siblings,

  /// The widget is part of a link whose one Tab stop is held outside it
  /// ([_EnclosingLink.focusHeldOutside]): by the paragraph's text run, whose
  /// link node holds the widget's node, or by the block link target around
  /// the block. It keeps the link's tap and click cursor but takes no focus.
  inRunLink,
}

/// The content of an [_InlineLink]: the widget, built in the link's context,
/// and the mode its semantics node takes. [focusNode] returns the focus node
/// of the link's [FocusableActionDetector], allocating it on the first call
/// (`null` while the link has no action); content that draws the link's node
/// itself reads it.
typedef _LinkContentBuilder = ({Widget child, _LinkNodeMode mode}) Function(
  BuildContext context,
  FocusNode? Function() focusNode,
);

/// A live link around one inline widget: pointer, keyboard and semantics
/// activation, the click cursor, and the link's semantics node.
///
/// It is one widget type in every [_LinkNodeMode], and its focus node lives
/// in its state, so a change between [_LinkNodeMode.merged] and
/// [_LinkNodeMode.siblings] (an image approved, or a builder's output
/// changing) changes only properties: the [FocusableActionDetector] and its
/// focus node stay mounted, and keyboard focus on the link survives. In
/// [_LinkNodeMode.inRunLink] it allocates no focus node and builds no
/// [FocusableActionDetector]; a [MouseRegion] keeps the click cursor.
///
/// With a [ring], the link draws that ring around its content while it holds
/// primary focus: the ring of a link whose content is one floated image.
final class _InlineLink extends StatefulWidget {
  const _InlineLink({
    super.key,
    required this.link,
    required this.content,
    required this.theme,
    this.ring,
  });

  final _EnclosingLink link;
  final _LinkContentBuilder content;

  /// The theme the link's title tooltip is drawn in.
  final MarkdownThemeData theme;
  final _LinkFocusRing? ring;

  @override
  State<_InlineLink> createState() => _InlineLinkState();
}

/// The focus ring of a link whose content is one floated image: drawn around
/// the content's box widened by [outsets], the float's gap on its text side,
/// so it goes around the image's margin box as a browser draws a focused
/// link's ring around a floated image's padding box.
@immutable
final class _LinkFocusRing {
  const _LinkFocusRing({
    required this.outsets,
    required this.color,
    required this.width,
    required this.radius,
  });

  /// The ring of a link around an image floated to [side], in [theme].
  factory _LinkFocusRing.float(
    MarkdownFloatSide side,
    MarkdownThemeData theme,
  ) {
    final double gap = theme.blockMetrics.floatGap;
    return _LinkFocusRing(
      outsets: side == MarkdownFloatSide.left
          ? EdgeInsets.only(right: gap)
          : EdgeInsets.only(left: gap),
      color: theme.accent,
      width: theme.chromeMetrics.focusBorderWidth,
      radius: theme.chromeMetrics.focusBorderRadius,
    );
  }

  final EdgeInsets outsets;
  final Color color;
  final double width;
  final double radius;

  @override
  bool operator ==(Object other) =>
      other is _LinkFocusRing &&
      other.outsets == outsets &&
      other.color == color &&
      other.width == width &&
      other.radius == radius;

  @override
  int get hashCode => Object.hash(outsets, color, width, radius);
}

/// Paints [ring] in the foreground of the link's content, one pixel outside
/// the widened box, as a paragraph rings a focused text-run control.
final class _LinkFocusRingPainter extends CustomPainter {
  const _LinkFocusRingPainter(this.ring);

  final _LinkFocusRing ring;

  @override
  void paint(Canvas canvas, Size size) {
    if (themeDrawsLine(ring.width)) {
      final Rect rect = ring.outsets
          .inflateRect(Offset.zero & size)
          .inflate(1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(ring.radius)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ring.width
          ..color = ring.color,
      );
    }
  }

  @override
  bool shouldRepaint(_LinkFocusRingPainter oldDelegate) =>
      oldDelegate.ring != ring;
}

final class _InlineLinkState extends State<_InlineLink> {
  static const Map<ShortcutActivator, Intent> _activateShortcuts =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      };

  FocusNode? _focusNode;

  /// Whether the link holds primary focus, read only with a ring.
  bool _ringShown = false;

  @override
  void dispose() {
    _focusNode?.dispose();
    super.dispose();
  }

  void _handleFocusChange(bool _) {
    final bool shown = _focusNode?.hasPrimaryFocus ?? false;
    if (shown != _ringShown && mounted) {
      setState(() {
        _ringShown = shown;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final _EnclosingLink link = widget.link;
    final VoidCallback? onTap = link.onTap;
    FocusNode? focusNode() => onTap == null
        ? _focusNode
        : (_focusNode ??= FocusNode(debugLabel: 'Markdown link'));
    final (:Widget child, :_LinkNodeMode mode) = widget.content(
      context,
      focusNode,
    );
    Widget current = child;
    if (onTap != null) {
      final Widget tappable = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        // The link's semantics node carries the tap; the detector adds none
        // of its own.
        excludeFromSemantics: true,
        child: DefaultSelectionStyle.merge(
          mouseCursor: SystemMouseCursors.click,
          child: current,
        ),
      );
      current = mode == _LinkNodeMode.inRunLink
          ? MouseRegion(cursor: SystemMouseCursors.click, child: tappable)
          : FocusableActionDetector(
              focusNode: focusNode(),
              onFocusChange: widget.ring == null ? null : _handleFocusChange,
              includeFocusSemantics: mode == _LinkNodeMode.merged,
              mouseCursor: SystemMouseCursors.click,
              shortcuts: _activateShortcuts,
              actions: <Type, Action<Intent>>{
                ActivateIntent: CallbackAction<ActivateIntent>(
                  onInvoke: (ActivateIntent _) {
                    onTap();
                    return null;
                  },
                ),
              },
              child: tappable,
            );
    }
    final _LinkFocusRing? ring = widget.ring;
    if (ring != null) {
      current = CustomPaint(
        foregroundPainter:
            _ringShown && mode == _LinkNodeMode.merged && onTap != null
            ? _LinkFocusRingPainter(ring)
            : null,
        child: current,
      );
    }
    if (mode == _LinkNodeMode.merged && link.widgetShowsTitle) {
      current = MarkdownTitleTooltip(
        title: link.node.title!,
        backgroundColor: _titleTooltipFill(widget.theme),
        textStyle: _titleTooltipTextStyle(widget.theme),
        includeSemantics: false,
        child: current,
      );
    }
    return _LinkSemantics(mode: mode, link: link, child: current);
  }
}

/// The semantics of an [_InlineLink], formed by [mode].
final class _LinkSemantics extends SingleChildRenderObjectWidget {
  const _LinkSemantics({required this.mode, required this.link, super.child});

  final _LinkNodeMode mode;
  final _EnclosingLink link;

  @override
  _RenderLinkSemantics createRenderObject(BuildContext context) =>
      _RenderLinkSemantics(mode: mode, link: link);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLinkSemantics renderObject,
  ) {
    renderObject
      ..mode = mode
      ..link = link;
  }
}

final class _RenderLinkSemantics extends RenderProxyBox
    implements MarkdownFlowTransparent {
  _RenderLinkSemantics({required this._mode, required this._link});

  _LinkNodeMode get mode => _mode;
  _LinkNodeMode _mode;
  set mode(_LinkNodeMode value) {
    if (value == _mode) {
      return;
    }
    _mode = value;
    markNeedsSemanticsUpdate();
  }

  _EnclosingLink get link => _link;
  _EnclosingLink _link;
  set link(_EnclosingLink value) {
    if (value == _link) {
      return;
    }
    _link = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_mode != _LinkNodeMode.merged) {
      return;
    }
    // A boundary keeps the link's flags out of the paragraph's own node.
    config
      ..isSemanticBoundary = true
      ..isMergingSemanticsOfDescendants = true
      ..isLink = true
      ..linkUrl = _link.url;
    if (_link.widgetShowsTitle) {
      config.tooltip = _link.node.title!;
    }
    final VoidCallback? onTap = _link.onTap;
    if (onTap != null) {
      config.onTap = onTap;
    }
  }
}

/// Internal widget that registers one or more anchor slugs with a
/// [MarkdownController] while mounted.
final class MarkdownAnchorTarget extends StatefulWidget {
  /// Creates a [MarkdownAnchorTarget].
  const MarkdownAnchorTarget({
    super.key,
    required this.slugs,
    required this.controller,
    required this.child,
  });

  /// Anchor slugs or IDs mapped to this widget's [BuildContext].
  final List<String> slugs;

  /// Optional controller receiving anchor registrations.
  final MarkdownController? controller;

  /// Child widget wrapped by this anchor target.
  final Widget child;

  @override
  State<MarkdownAnchorTarget> createState() => _MarkdownAnchorTargetState();
}

final class _MarkdownAnchorTargetState extends State<MarkdownAnchorTarget> {
  @override
  void initState() {
    super.initState();
    _registerAll(widget.controller, widget.slugs);
  }

  @override
  void didUpdateWidget(MarkdownAnchorTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller) ||
        !_stringListEquals(oldWidget.slugs, widget.slugs)) {
      _unregisterAll(oldWidget.controller, oldWidget.slugs);
      _registerAll(widget.controller, widget.slugs);
    }
  }

  @override
  void dispose() {
    _unregisterAll(widget.controller, widget.slugs);
    super.dispose();
  }

  void _registerAll(MarkdownController? controller, List<String> slugs) {
    if (controller == null) {
      return;
    }
    for (final String slug in slugs) {
      if (slug.isNotEmpty) {
        controller.registerAnchor(slug, context);
      }
    }
  }

  void _unregisterAll(MarkdownController? controller, List<String> slugs) {
    if (controller == null) {
      return;
    }
    for (final String slug in slugs) {
      if (slug.isNotEmpty) {
        controller.unregisterAnchor(slug, context);
      }
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Returns `true` when [nodes] contains only simple text/style inline nodes
/// with zero links, gesture recognizers, anchors, or embedded [WidgetSpan]s.
bool canBuildFastSimpleInlines(List<MarkdownInlineNode> nodes) {
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    switch (node) {
      case TextNode():
      case SoftBreakNode():
      case HardBreakNode():
      case InlineBreakNode():
      case CodeSpanNode():
        continue;
      case EmphasisNode():
        if (!canBuildFastSimpleInlines(node.children)) {
          return false;
        }
      case StrongNode():
        if (!canBuildFastSimpleInlines(node.children)) {
          return false;
        }
      case StrikethroughNode():
        if (!canBuildFastSimpleInlines(node.children)) {
          return false;
        }
      case HighlightNode():
        if (!canBuildFastSimpleInlines(node.children)) {
          return false;
        }
      case SubscriptNode():
      case SuperscriptNode():
      case LinkNode():
      case ImageNode():
      case PictureInlineNode():
      case MathInlineNode():
      case FootnoteRefNode():
      case KbdInlineNode():
      case AbbrInlineNode():
      case AnchorInlineNode():
      case RawHtmlInlineNode():
        return false;
    }
  }
  return true;
}

String _drawnSingleChildText(
  List<MarkdownInlineNode> nodes,
  List<MarkdownInlineNode> children, {
  required bool softBreakAsHardBreak,
}) {
  final DrawnInline walker = DrawnInline(
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  walker.enterList(nodes, 0, 1, parentIndex: null);
  walker.enterList(children, 0, 1, parentIndex: 0);
  final String text = walker.text(children, 0);
  walker.exitList();
  walker.exitList();
  return text;
}

/// Builds a pure [InlineSpan] and plain-text string for a verified-simple
/// [nodes] list (caller must ensure [canBuildFastSimpleInlines] is `true`),
/// with the offsets of the tabs its code spans hold
/// ([InlineRunTables.codeTabOffsets]; the span holds no placeholder, so an
/// offset in the plain text is its layout offset), or `null` when they hold
/// none.
({InlineSpan span, String plainText, Int32List? codeTabOffsets})
buildFastSimpleInlineSpan(
  List<MarkdownInlineNode> nodes,
  TextStyle effectiveStyle,
  MarkdownThemeData theme, {
  TextStyle? cachedCodeSpanStyle,
  bool softBreakAsHardBreak = false,
}) {
  if (nodes.isEmpty) {
    return (
      span: TextSpan(text: '', style: effectiveStyle),
      plainText: '',
      codeTabOffsets: null,
    );
  }
  if (nodes.length == 1) {
    final MarkdownInlineNode single = nodes.first;
    switch (single) {
      case CodeSpanNode():
        if (single.literal.isEmpty) {
          return (
            span: TextSpan(text: '', style: effectiveStyle),
            plainText: '',
            codeTabOffsets: null,
          );
        }
        final TextStyle codeStyle =
            cachedCodeSpanStyle ??
            inlineCodeRunStyle(effectiveStyle, theme, keepForeground: false);
        final List<int> tabs = <int>[];
        _addCodeTabOffsets(tabs, single.literal, 0);
        return (
          span: TextSpan(text: single.literal, style: codeStyle),
          plainText: single.literal,
          codeTabOffsets: tabs.isEmpty ? null : Int32List.fromList(tabs),
        );
      case TextNode():
        final DrawnInline walker = DrawnInline(
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
        walker.enterList(nodes, 0, 1, parentIndex: null);
        final String text = walker.text(nodes, 0);
        walker.exitList();
        return (
          span: TextSpan(text: text, style: effectiveStyle),
          plainText: text,
          codeTabOffsets: null,
        );
      case SoftBreakNode():
        final DrawnInline walker = DrawnInline(
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
        walker.enterList(nodes, 0, 1, parentIndex: null);
        final String text = walker.softBreak(nodes, 0);
        walker.exitList();
        return (
          span: TextSpan(text: text, style: effectiveStyle),
          plainText: text,
          codeTabOffsets: null,
        );
      case HardBreakNode():
      case InlineBreakNode():
        final DrawnInline walker = DrawnInline(
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
        walker.enterList(nodes, 0, 1, parentIndex: null);
        final String text = walker.forcedBreak(nodes, 0) ? '\n' : '';
        walker.exitList();
        return (
          span: TextSpan(text: text, style: effectiveStyle),
          plainText: text,
          codeTabOffsets: null,
        );
      case StrongNode():
        if (single.children.length == 1 && single.children.first is TextNode) {
          final String text = _drawnSingleChildText(
            nodes,
            single.children,
            softBreakAsHardBreak: softBreakAsHardBreak,
          );
          return (
            span: TextSpan(
              text: text,
              style: effectiveStyle.copyWith(fontWeight: FontWeight.w700),
            ),
            plainText: text,
            codeTabOffsets: null,
          );
        }
      case EmphasisNode():
        if (single.children.length == 1 && single.children.first is TextNode) {
          final String text = _drawnSingleChildText(
            nodes,
            single.children,
            softBreakAsHardBreak: softBreakAsHardBreak,
          );
          return (
            span: TextSpan(
              text: text,
              style: effectiveStyle.copyWith(fontStyle: FontStyle.italic),
            ),
            plainText: text,
            codeTabOffsets: null,
          );
        }
      default:
        break;
    }
  }

  final StringBuffer plainBuffer = StringBuffer();
  final DrawnInline walker = DrawnInline(
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  final List<int> codeTabs = <int>[];
  final List<InlineSpan> spans = _buildSimpleInlineChildren(
    nodes,
    effectiveStyle,
    theme,
    plainBuffer,
    walker,
    codeTabs,
    parentIndex: null,
    cachedCodeSpanStyle: cachedCodeSpanStyle,
  );
  return (
    span: TextSpan(style: effectiveStyle, children: spans),
    plainText: plainBuffer.toString(),
    codeTabOffsets: codeTabs.isEmpty ? null : Int32List.fromList(codeTabs),
  );
}

/// Adds to [tabs] the offset of each tab of [literal], a code span's text
/// that starts at offset [start].
void _addCodeTabOffsets(List<int> tabs, String literal, int start) {
  for (
    int i = literal.indexOf('\t');
    i >= 0;
    i = literal.indexOf('\t', i + 1)
  ) {
    tabs.add(start + i);
  }
}

void _appendStyledSimpleSpan(
  List<InlineSpan> result,
  List<MarkdownInlineNode> children,
  TextStyle childStyle,
  MarkdownThemeData theme,
  StringBuffer plainBuffer,
  DrawnInline walker,
  List<int> codeTabs, {
  required int parentIndex,
}) {
  if (children.isEmpty) {
    return;
  }
  if (children.length == 1) {
    final MarkdownInlineNode single = children.first;
    switch (single) {
      case TextNode():
        walker.enterList(children, 0, 1, parentIndex: parentIndex);
        final String text = walker.text(children, 0);
        walker.exitList();
        if (text.isNotEmpty) {
          plainBuffer.write(text);
          result.add(TextSpan(text: text, style: childStyle));
        }
        return;
      case SoftBreakNode():
        walker.enterList(children, 0, 1, parentIndex: parentIndex);
        final String text = walker.softBreak(children, 0);
        walker.exitList();
        if (text.isNotEmpty) {
          plainBuffer.write(text);
          result.add(TextSpan(text: text, style: childStyle));
        }
        return;
      case HardBreakNode():
      case InlineBreakNode():
        walker.enterList(children, 0, 1, parentIndex: parentIndex);
        final bool draws = walker.forcedBreak(children, 0);
        walker.exitList();
        if (draws) {
          plainBuffer.write('\n');
          result.add(TextSpan(text: '\n', style: childStyle));
        }
        return;
      default:
        break;
    }
  }
  final List<InlineSpan> childSpans = _buildSimpleInlineChildren(
    children,
    childStyle,
    theme,
    plainBuffer,
    walker,
    codeTabs,
    parentIndex: parentIndex,
  );
  if (childSpans.isNotEmpty) {
    result.add(TextSpan(style: childStyle, children: childSpans));
  }
}

/// Builds the spans of [nodes] into [plainBuffer]'s run, adding the offset
/// of each tab a code span holds to [codeTabs].
List<InlineSpan> _buildSimpleInlineChildren(
  List<MarkdownInlineNode> nodes,
  TextStyle style,
  MarkdownThemeData theme,
  StringBuffer plainBuffer,
  DrawnInline walker,
  List<int> codeTabs, {
  required int? parentIndex,
  TextStyle? cachedCodeSpanStyle,
}) {
  walker.enterList(nodes, 0, nodes.length, parentIndex: parentIndex);
  final List<InlineSpan> result = <InlineSpan>[];
  String? singlePlain;
  StringBuffer? runBuf;

  void flushPlain() {
    if (runBuf != null && runBuf!.isNotEmpty) {
      final String s = runBuf.toString();
      plainBuffer.write(s);
      result.add(TextSpan(text: s));
      runBuf!.clear();
    } else if (singlePlain != null) {
      plainBuffer.write(singlePlain);
      result.add(TextSpan(text: singlePlain));
      singlePlain = null;
    }
  }

  void pushPlain(String piece) {
    if (runBuf != null && runBuf!.isNotEmpty) {
      runBuf!.write(piece);
    } else if (singlePlain != null) {
      (runBuf ??= StringBuffer())
        ..write(singlePlain)
        ..write(piece);
      singlePlain = null;
    } else {
      singlePlain = piece;
    }
  }

  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    switch (node) {
      case TextNode():
        final String text = walker.text(nodes, i);
        if (text.isNotEmpty) {
          pushPlain(text);
        }
      case SoftBreakNode():
        final String text = walker.softBreak(nodes, i);
        if (text.isNotEmpty) {
          pushPlain(text);
        }
      case HardBreakNode():
      case InlineBreakNode():
        if (walker.forcedBreak(nodes, i)) {
          pushPlain('\n');
        }
      case CodeSpanNode():
        final String literal = node.literal;
        walker.atom(nonEmpty: literal.isNotEmpty);
        if (literal.isEmpty) {
          break;
        }
        flushPlain();
        _addCodeTabOffsets(codeTabs, literal, plainBuffer.length);
        plainBuffer.write(literal);
        final TextStyle codeStyle =
            cachedCodeSpanStyle ??
            inlineCodeRunStyle(style, theme, keepForeground: false);
        result.add(TextSpan(text: literal, style: codeStyle));
      case EmphasisNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          style.copyWith(fontStyle: FontStyle.italic),
          theme,
          plainBuffer,
          walker,
          codeTabs,
          parentIndex: i,
        );
      case StrongNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          style.copyWith(fontWeight: FontWeight.w700),
          theme,
          plainBuffer,
          walker,
          codeTabs,
          parentIndex: i,
        );
      case StrikethroughNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          style.copyWith(
            decoration: _combineDecoration(
              style.decoration,
              TextDecoration.lineThrough,
            ),
          ),
          theme,
          plainBuffer,
          walker,
          codeTabs,
          parentIndex: i,
        );
      case HighlightNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          theme.resolveHighlightStyle(style),
          theme,
          plainBuffer,
          walker,
          codeTabs,
          parentIndex: i,
        );
      default:
        break;
    }
  }
  flushPlain();
  walker.exitList();
  return result;
}

/// Selects the first candidate URL from [node] for [brightness] when
/// `resolveHtml` is enabled.
String selectPictureSource(PictureInlineNode node, Brightness brightness) {
  String firstUrlOf(String srcset) {
    if (srcset.isEmpty) {
      return '';
    }
    final List<SrcsetCandidate> candidates = parseSrcsetCandidates(srcset);
    return candidates.isNotEmpty ? candidates.first.url : '';
  }

  if (brightness == Brightness.dark) {
    final String darkUrl = firstUrlOf(node.darkSource);
    if (darkUrl.isNotEmpty) {
      return darkUrl;
    }
    if (node.lightSource.isNotEmpty) {
      return node.lightSource;
    }
    return firstUrlOf(node.lightSourceSet);
  }
  final String lightSetUrl = firstUrlOf(node.lightSourceSet);
  if (lightSetUrl.isNotEmpty) {
    return lightSetUrl;
  }
  if (node.lightSource.isNotEmpty) {
    return node.lightSource;
  }
  return firstUrlOf(node.darkSource);
}

bool _containsFloatedMediaInline(List<MarkdownInlineNode> nodes) {
  for (final MarkdownInlineNode node in nodes) {
    if (_nodeContainsFloatedMedia(node)) {
      return true;
    }
  }
  return false;
}

bool _nodeContainsFloatedMedia(MarkdownInlineNode node) => switch (node) {
  ImageNode(:final String? align) ||
  PictureInlineNode(:final String? align) => floatSideOf(align) != null,
  EmphasisNode(:final List<MarkdownInlineNode> children) ||
  StrongNode(:final List<MarkdownInlineNode> children) ||
  StrikethroughNode(:final List<MarkdownInlineNode> children) ||
  HighlightNode(:final List<MarkdownInlineNode> children) ||
  SubscriptNode(:final List<MarkdownInlineNode> children) ||
  SuperscriptNode(:final List<MarkdownInlineNode> children) ||
  LinkNode(:final List<MarkdownInlineNode> children) ||
  KbdInlineNode(:final List<MarkdownInlineNode> children) ||
  AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
  AnchorInlineNode(
    :final List<MarkdownInlineNode> children,
  ) => _containsFloatedMediaInline(children),
  TextNode() ||
  SoftBreakNode() ||
  HardBreakNode() ||
  InlineBreakNode() ||
  CodeSpanNode() ||
  MathInlineNode() ||
  FootnoteRefNode() ||
  RawHtmlInlineNode() => false,
};

/// What a [MarkdownInlineText] that [inlineLeafFor] builds is built from,
/// beside the inputs [inlineLeafFor] takes itself.
typedef InlineRunInputs = ({
  TextStyle baseStyle,
  MarkdownThemeData theme,
  MarkdownBuilderDelegates delegates,
  MarkdownUrlPolicy urlPolicy,
  TextAlign textAlign,
  bool remoteImagesApproved,
  VoidCallback? onRequestLoadRemoteImages,
  SourceSpan? positionSpan,
  Object? selectionToken,
  bool insideBlockLinkTarget,
});

/// The leaf a block draws [nodes] with when the block's own builder does not
/// decide it, or `null` when the caller should build its text leaf:
///
/// * under [resolveHtml], a run whose nodes hold a floated image
///   (`img align="left|right"`) is a [MarkdownInlineText] built from [run]
///   whose leaf is a [MarkdownFlowText] carrying [chrome], with the
///   [backLinkRun] and [inlineBlocks] after the nodes; a run whose only drawn
///   content is floats has no line, and the flow text gives it no text
///   height;
/// * nodes that draw no text line, with neither a [backLinkRun] nor an
///   inline block ([inlineBlocks]) after them, are a chrome-only
///   [LinelessMarkdownInlines] box (wrapped directly in
///   [MarkdownAnchorTarget] when [controller] is non-null and [nodes]
///   contain inline anchor targets);
/// * in a block that [mayReceiveFloats] from the blocks before it, any other
///   run is a [MarkdownInlineText] whose leaf is a [MarkdownFlowText]
///   carrying [chrome], as for a run that holds a floated image, so its
///   lines lie beside those floats; a caller with a fast path of its own
///   takes this leaf instead.
///
/// A run that holds an inline block always draws a line: the footnote inline
/// group of a bullet list (see [MarkdownInlineText.inlineBlocks]).
Widget? inlineLeafFor(
  BuildContext context, {
  required List<MarkdownInlineNode> nodes,
  FastTextChrome chrome = FastTextChrome.none,
  bool mayReceiveFloats = false,
  FootnoteBackLinkRun? backLinkRun,
  List<Widget> inlineBlocks = const <Widget>[],
  MarkdownController? controller,
  MarkdownRenderEnvironment? environment,
  bool resolveHtml = false,
  bool lowercaseAuthorIds = false,
  bool softBreakAsHardBreak = false,
  required InlineRunInputs run,
}) {
  Widget flowText() => MarkdownInlineText(
    nodes: nodes,
    baseStyle: run.baseStyle,
    theme: run.theme,
    delegates: run.delegates,
    urlPolicy: run.urlPolicy,
    controller: controller,
    textAlign: run.textAlign,
    remoteImagesApproved: run.remoteImagesApproved,
    onRequestLoadRemoteImages: run.onRequestLoadRemoteImages,
    environment: environment,
    backLinkRun: backLinkRun,
    inlineBlocks: inlineBlocks,
    positionSpan: run.positionSpan,
    resolveHtml: resolveHtml,
    lowercaseAuthorIds: lowercaseAuthorIds,
    softBreakAsHardBreak: softBreakAsHardBreak,
    selectionToken: run.selectionToken,
    insideBlockLinkTarget: run.insideBlockLinkTarget,
    flowText: true,
    flowChrome: chrome,
    mayReceiveFloats: mayReceiveFloats,
  );
  if (resolveHtml && _containsFloatedMediaInline(nodes)) {
    return flowText();
  }
  if (backLinkRun != null ||
      inlineBlocks.isNotEmpty ||
      inlinesDrawLine(
        nodes,
        resolveHtml: resolveHtml,
        softBreakAsHardBreak: softBreakAsHardBreak,
      )) {
    return mayReceiveFloats ? flowText() : null;
  }
  final TextDirection textDirection =
      environment?.textDirection ??
      Directionality.maybeOf(context) ??
      TextDirection.ltr;
  final Widget box = LinelessMarkdownInlines(
    chrome: chrome,
    textDirection: textDirection,
  );
  if (controller == null || nodes.isEmpty) {
    return box;
  }
  final List<String> slugs = <String>[];
  _collectLinelessAnchorSlugs(
    nodes,
    slugs,
    resolveHtml: resolveHtml,
    lowercaseAuthorIds: lowercaseAuthorIds,
  );
  if (slugs.isEmpty) {
    return box;
  }
  return MarkdownAnchorTarget(slugs: slugs, controller: controller, child: box);
}

/// Returns the anchor slugs registered for [node] (`id` when explicit and
/// non-empty, plus non-empty `name` when distinct from an explicit `id`).
List<String> anchorInlineNodeSlugs(AnchorInlineNode node) {
  final bool hasExplicitId = rawAnchorHasExplicitId(node);
  final String? name = node.name;
  return <String>[
    if (hasExplicitId && node.id.isNotEmpty) node.id,
    if (name != null && name.isNotEmpty && (!hasExplicitId || name != node.id))
      name,
  ];
}

/// Returns the non-empty anchor slug carried by [directive] when its kind is
/// [RawInlineDirectiveKind.anchor], or `null` otherwise.
///
/// Under [resolveHtml], converts the attribute value through
/// [githubAuthorIdOf] using [lowercaseAuthorIds], returning `null` when the
/// converted identifier is empty.
String? rawAnchorDirectiveSlug(
  RawInlineDirective directive, {
  bool resolveHtml = false,
  bool lowercaseAuthorIds = false,
}) {
  if (directive.kind != RawInlineDirectiveKind.anchor) {
    return null;
  }
  final String? value = directive.value;
  if (value == null || value.isEmpty) {
    return null;
  }
  if (!resolveHtml) {
    return value;
  }
  final String converted = githubAuthorIdOf(
    value,
    lowercase: lowercaseAuthorIds,
  );
  return converted.isEmpty ? null : converted;
}

/// Returns the anchor slugs registered for [node] under [resolveHtml] (`id` and
/// distinct `name` attributes from a resolved HTML `<a>` link), or an empty
/// list when [resolveHtml] is `false` or neither attribute is set.
List<String> linkNodeAnchorSlugs(LinkNode node, {required bool resolveHtml}) {
  if (!resolveHtml) {
    return const <String>[];
  }
  final String? anchorId = rawLinkAnchorId(node);
  final String? anchorName = rawLinkAnchorName(node);
  final bool hasId = anchorId != null && anchorId.isNotEmpty;
  final bool hasName =
      anchorName != null && anchorName.isNotEmpty && anchorName != anchorId;
  if (!hasId && !hasName) {
    return const <String>[];
  }
  return <String>[if (hasId) anchorId, if (hasName) anchorName];
}

void _collectLinelessAnchorSlugs(
  List<MarkdownInlineNode> nodes,
  List<String> out, {
  required bool resolveHtml,
  required bool lowercaseAuthorIds,
}) {
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    switch (node) {
      case AnchorInlineNode():
        final List<String> slugs = anchorInlineNodeSlugs(node);
        if (slugs.isNotEmpty) {
          out.addAll(slugs);
        }
        if (node.children.isNotEmpty) {
          _collectLinelessAnchorSlugs(
            node.children,
            out,
            resolveHtml: resolveHtml,
            lowercaseAuthorIds: lowercaseAuthorIds,
          );
        }
      case RawHtmlInlineNode():
        final String? anchorId = rawAnchorDirectiveSlug(
          parseRawInlineDirective(node.html, resolveHtml: resolveHtml),
          resolveHtml: resolveHtml,
          lowercaseAuthorIds: lowercaseAuthorIds,
        );
        if (anchorId != null) {
          out.add(anchorId);
        }
      case LinkNode():
        final List<String> linkSlugs = linkNodeAnchorSlugs(
          node,
          resolveHtml: resolveHtml,
        );
        if (linkSlugs.isNotEmpty) {
          out.addAll(linkSlugs);
        }
        if (node.children.isNotEmpty) {
          _collectLinelessAnchorSlugs(
            node.children,
            out,
            resolveHtml: resolveHtml,
            lowercaseAuthorIds: lowercaseAuthorIds,
          );
        }
      case EmphasisNode(:final List<MarkdownInlineNode> children) ||
          StrongNode(:final List<MarkdownInlineNode> children) ||
          StrikethroughNode(:final List<MarkdownInlineNode> children) ||
          HighlightNode(:final List<MarkdownInlineNode> children) ||
          SubscriptNode(:final List<MarkdownInlineNode> children) ||
          SuperscriptNode(:final List<MarkdownInlineNode> children) ||
          KbdInlineNode(:final List<MarkdownInlineNode> children) ||
          AbbrInlineNode(:final List<MarkdownInlineNode> children):
        if (children.isNotEmpty) {
          _collectLinelessAnchorSlugs(
            children,
            out,
            resolveHtml: resolveHtml,
            lowercaseAuthorIds: lowercaseAuthorIds,
          );
        }
      case TextNode() ||
          SoftBreakNode() ||
          HardBreakNode() ||
          InlineBreakNode() ||
          CodeSpanNode() ||
          ImageNode() ||
          PictureInlineNode() ||
          MathInlineNode() ||
          FootnoteRefNode():
        break;
    }
  }
}

/// The leaf of a built inline run: [span], whose root carries the run's
/// style, with [tables] resolved against it.
///
/// [inlineLeafFor] chooses before a run is built; this chooses after,
/// because the builder records the tabs of the run's code text
/// ([InlineRunTables.codeTabOffsets]) as it builds it:
///
/// * with [flowText] (a run [inlineLeafFor] gives a floated image) it is a
///   [MarkdownFlowText] that draws [flowChrome];
/// * a run with no inline widget ([hasWidgetSpan]), no control, and no tap
///   recognizer ([hasRecognizers]) or no shifted run is a
///   [FastMarkdownText], drawn by its own leaf render box when the run has
///   no recognizer; a run that holds tab offsets is one only without a
///   recognizer, since that render box ([RenderMarkdownParagraph]) runs the
///   tab pass;
/// * any other run that holds tab offsets is a [MarkdownFlowText], which
///   lays its own text out, so no tab offsets reach a rich paragraph;
/// * any other run is a [MarkdownRichText].
///
/// A flow text or rich paragraph of a run with controls is built inside an
/// [InlineControlScope]. [theme], [controller] and [resolveHtml] are the
/// run's, and [textAlign] its alignment ([TextAlign.start] when `null`).
///
/// [env] is the environment the leaf is drawn in. A run drawn inside an
/// inline widget of another run (a keycap's run, or an abbreviation's label
/// for a custom builder) passes none: without tab offsets it is the
/// [MarkdownRichText] it was, which reads its environment where it is
/// mounted, and with them it is chosen where it is mounted, from the
/// environment there, so its stops are measured from its own starting
/// content edge (an inline-block is a block container, CSS Text 3 §4.2).
Widget inlineRunLeafOf(
  TextSpan span,
  InlineRunTables tables, {
  required bool hasWidgetSpan,
  required bool hasRecognizers,
  required bool flowText,
  required MarkdownThemeData theme,
  required MarkdownController? controller,
  required bool resolveHtml,
  required MarkdownRenderEnvironment? env,
  TextAlign? textAlign,
  Object? selectionToken,
  FastTextChrome flowChrome = FastTextChrome.none,
  bool mayReceiveFloats = false,
}) {
  final bool holdsTabs = tables.codeTabOffsets != null;
  if (env == null) {
    if (!holdsTabs) {
      return _runLeafWithControls(
        tables,
        theme: theme,
        controller: controller,
        resolveHtml: resolveHtml,
        build: (focusedControlId, focusState) => _richRunLeaf(
          span,
          tables,
          theme: theme,
          env: null,
          textAlign: textAlign,
          focusedControlId: focusedControlId,
          focusState: focusState,
        ),
      );
    }
    return Builder(
      builder: (BuildContext context) => inlineRunLeafOf(
        span,
        tables,
        hasWidgetSpan: hasWidgetSpan,
        hasRecognizers: hasRecognizers,
        flowText: flowText,
        theme: theme,
        controller: controller,
        resolveHtml: resolveHtml,
        env: MarkdownRenderEnvironment.resolve(context),
        textAlign: textAlign ?? DefaultTextStyle.of(context).textAlign,
        selectionToken: selectionToken,
        flowChrome: flowChrome,
        mayReceiveFloats: mayReceiveFloats,
      ),
    );
  }
  if (!flowText &&
      !hasWidgetSpan &&
      tables.controls.isEmpty &&
      (holdsTabs
          ? !hasRecognizers
          : !hasRecognizers || tables.shiftedRuns.isEmpty)) {
    final TextSpan rootSpan = env.applySpacingOverrides(span);
    return FastMarkdownText(
      span: rootSpan,
      plainText: rootSpan.toPlainText(includeSemanticsLabels: false),
      effectiveStyle: span.style ?? const TextStyle(),
      resolvedTextAlign: textAlign ?? TextAlign.start,
      resolvedTextDirection: env.textDirection,
      resolvedTextScaler: env.textScaler,
      resolvedLocale: env.locale,
      selectionRegistrar: env.selectionRegistrar,
      selectionColor: env.selectionColor,
      selectionMouseCursor: env.selectionMouseCursor,
      useLeafRenderBox: !hasRecognizers,
      selectionToken: selectionToken,
      tables: tables,
    );
  }
  final bool flow = flowText || holdsTabs;
  return _runLeafWithControls(
    tables,
    theme: theme,
    controller: controller,
    resolveHtml: resolveHtml,
    build: (focusedControlId, focusState) => flow
        ? _flowRunLeaf(
            span,
            tables,
            theme: theme,
            env: env,
            textAlign: textAlign,
            chrome: flowText ? flowChrome : FastTextChrome.none,
            mayReceiveFloats: mayReceiveFloats,
            focusedControlId: focusedControlId,
            focusState: focusState,
          )
        : _richRunLeaf(
            span,
            tables,
            theme: theme,
            env: env,
            textAlign: textAlign,
            focusedControlId: focusedControlId,
            focusState: focusState,
          ),
  );
}

/// The leaf [build] gives a run, inside an [InlineControlScope] that
/// passes it the focused control and the focus state when [tables] holds
/// controls, otherwise with neither.
Widget _runLeafWithControls(
  InlineRunTables tables, {
  required MarkdownThemeData theme,
  required MarkdownController? controller,
  required bool resolveHtml,
  required Widget Function(
    ValueListenable<String?>? focusedControlId,
    InlineControlFocusState? focusState,
  )
  build,
}) {
  if (tables.controls.isEmpty) {
    return build(null, null);
  }
  return InlineControlScope(
    tables: tables,
    controller: controller,
    resolveHtml: resolveHtml,
    tooltipBackgroundColor: _titleTooltipFill(theme),
    tooltipTextStyle: _titleTooltipTextStyle(theme),
    builder: (
      BuildContext context,
      ValueListenable<String?> focusedControlId,
      InlineControlFocusState focusState,
    ) => build(focusedControlId, focusState),
  );
}

/// A run's [MarkdownFlowText], with the environment's text-spacing
/// overrides merged into [span], as a [MarkdownRichText] merges them.
Widget _flowRunLeaf(
  TextSpan span,
  InlineRunTables tables, {
  required MarkdownThemeData theme,
  required MarkdownRenderEnvironment env,
  required TextAlign? textAlign,
  required FastTextChrome chrome,
  required bool mayReceiveFloats,
  required ValueListenable<String?>? focusedControlId,
  required InlineControlFocusState? focusState,
}) {
  final MarkdownChromeMetrics metrics = theme.chromeMetrics;
  return MarkdownFlowText(
    span: env.applySpacingOverrides(span),
    tables: tables,
    textDirection: env.textDirection,
    textAlign: textAlign ?? TextAlign.start,
    textScaler: env.textScaler,
    locale: env.locale,
    chrome: chrome,
    floatGap: theme.blockMetrics.floatGap,
    mayReceiveFloats: mayReceiveFloats,
    selectionColor: env.selectionColor,
    focusedControlId: focusedControlId,
    focusState: focusState,
    focusBorderColor: theme.accent,
    focusBorderWidth: metrics.focusBorderWidth,
    focusBorderRadius: metrics.focusBorderRadius,
  );
}

/// A run's [MarkdownRichText]; without [env] it reads its direction, scaler,
/// locale and selection colour where it is mounted.
Widget _richRunLeaf(
  TextSpan span,
  InlineRunTables tables, {
  required MarkdownThemeData theme,
  required MarkdownRenderEnvironment? env,
  required TextAlign? textAlign,
  required ValueListenable<String?>? focusedControlId,
  required InlineControlFocusState? focusState,
}) {
  if (focusedControlId == null) {
    return createMarkdownRichText(
      span,
      textAlign: textAlign,
      textDirection: env?.textDirection,
      textScaler: env?.textScaler,
      locale: env?.locale,
      selectionColor: env?.selectionColor,
      tables: tables,
    );
  }
  final MarkdownChromeMetrics metrics = theme.chromeMetrics;
  return createMarkdownRichText(
    span,
    textAlign: textAlign,
    textDirection: env?.textDirection,
    textScaler: env?.textScaler,
    locale: env?.locale,
    selectionColor: env?.selectionColor,
    tables: tables,
    focusedControlId: focusedControlId,
    focusState: focusState,
    focusBorderColor: theme.accent,
    focusBorderWidth: metrics.focusBorderWidth,
    focusBorderRadius: metrics.focusBorderRadius,
  );
}

/// Renders a list of [MarkdownInlineNode]s using [inlineLeafFor] when no line
/// is drawn, [FastMarkdownText] when [nodes] contains only simple text/style
/// inlines and neither a [backLinkRun] nor an inline block ([inlineBlocks])
/// follows them, or [MarkdownInlineText] otherwise.
///
/// [chrome] is what the lineless or fast leaf draws around the text; the
/// [MarkdownInlineText] fallback applies only its content padding and its
/// minimum and maximum width.
Widget buildFastOrRichInlineText(
  BuildContext context, {
  required List<MarkdownInlineNode> nodes,
  required TextStyle baseStyle,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  MarkdownController? controller,
  TextAlign textAlign = TextAlign.start,
  bool remoteImagesApproved = false,
  VoidCallback? onRequestLoadRemoteImages,
  MarkdownRenderEnvironment? environment,
  TextStyle? effectiveStyleOverride,
  FastTextChrome chrome = FastTextChrome.none,
  FootnoteBackLinkRun? backLinkRun,
  List<Widget> inlineBlocks = const <Widget>[],
  SourceSpan? positionSpan,
  bool resolveHtml = false,
  bool lowercaseAuthorIds = false,
  bool softBreakAsHardBreak = false,
  Object? selectionToken,
  bool insideBlockLinkTarget = false,
  bool mayReceiveFloats = false,
}) {
  final Widget? lineless = inlineLeafFor(
    context,
    nodes: nodes,
    chrome: chrome,
    mayReceiveFloats: mayReceiveFloats,
    backLinkRun: backLinkRun,
    inlineBlocks: inlineBlocks,
    controller: controller,
    environment: environment,
    resolveHtml: resolveHtml,
    lowercaseAuthorIds: lowercaseAuthorIds,
    softBreakAsHardBreak: softBreakAsHardBreak,
    run: (
      baseStyle: baseStyle,
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      textAlign: textAlign,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      positionSpan: positionSpan,
      selectionToken: selectionToken,
      insideBlockLinkTarget: insideBlockLinkTarget,
    ),
  );
  if (lineless != null) {
    return lineless;
  }
  if (backLinkRun == null &&
      inlineBlocks.isEmpty &&
      canBuildFastSimpleInlines(nodes)) {
    final MarkdownRenderEnvironment env =
        environment ?? MarkdownRenderEnvironment.resolve(context);
    final TextStyle effectiveStyle =
        effectiveStyleOverride ?? env.resolveTextStyle(baseStyle);
    final ({InlineSpan span, String plainText, Int32List? codeTabOffsets})
    built = buildFastSimpleInlineSpan(
      nodes,
      effectiveStyle,
      theme,
      softBreakAsHardBreak: softBreakAsHardBreak,
    );
    return FastMarkdownText(
      span: built.span,
      plainText: built.plainText,
      effectiveStyle: effectiveStyle,
      resolvedTextAlign: textAlign,
      resolvedTextDirection: env.textDirection,
      resolvedTextScaler: env.textScaler,
      resolvedLocale: env.locale,
      selectionRegistrar: env.selectionRegistrar,
      selectionColor: env.selectionColor,
      selectionMouseCursor: env.selectionMouseCursor,
      useLeafRenderBox: true,
      chrome: chrome,
      selectionToken: selectionToken,
      tables: built.codeTabOffsets == null
          ? InlineRunTables.empty
          : InlineRunTables(codeTabOffsets: built.codeTabOffsets),
    );
  }
  final Widget rich = MarkdownInlineText(
    nodes: nodes,
    baseStyle: baseStyle,
    theme: theme,
    delegates: delegates,
    urlPolicy: urlPolicy,
    controller: controller,
    textAlign: textAlign,
    remoteImagesApproved: remoteImagesApproved,
    onRequestLoadRemoteImages: onRequestLoadRemoteImages,
    environment: environment,
    backLinkRun: backLinkRun,
    inlineBlocks: inlineBlocks,
    positionSpan: positionSpan,
    resolveHtml: resolveHtml,
    lowercaseAuthorIds: lowercaseAuthorIds,
    softBreakAsHardBreak: softBreakAsHardBreak,
    selectionToken: selectionToken,
    insideBlockLinkTarget: insideBlockLinkTarget,
  );
  final EdgeInsetsGeometry? contentPadding = chrome.contentPadding;
  final double? minWidth = chrome.minWidth;
  final double? maxWidth = chrome.maxWidth;
  if (contentPadding == null && minWidth == null && maxWidth == null) {
    return rich;
  }
  Widget wrapped = rich;
  if (contentPadding != null) {
    wrapped = Padding(padding: contentPadding, child: wrapped);
  }
  if (minWidth != null || maxWidth != null) {
    wrapped = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: minWidth ?? 0.0,
        maxWidth: maxWidth ?? double.infinity,
      ),
      child: wrapped,
    );
  }
  return wrapped;
}

/// The back-links of one footnote definition, drawn by [MarkdownInlineText]
/// in the text run of the definition's last paragraph or of a line of their
/// own.
@immutable
final class FootnoteBackLinkRun {
  /// Creates a [FootnoteBackLinkRun].
  const FootnoteBackLinkRun({
    required this.label,
    required this.index,
    required this.count,
    required this.leadingSpace,
    required this.onNavigate,
  }) : assert(count > 0);

  /// The definition's label, which keys each back-link's recognizer.
  final String label;

  /// The definition's number, read in each back-link's spoken label.
  final int index;

  /// How many back-links the run draws: one per reference to the definition.
  final int count;

  /// Whether a space precedes the first back-link, as it does after a
  /// paragraph that draws a line.
  final bool leadingSpace;

  /// Navigates to the reference of the given 1-based occurrence.
  final void Function(int occurrence) onNavigate;

  /// What the run draws and reads, apart from [onNavigate], whose target the
  /// label and the render context around the run give.
  Object get drawnFacts => (label, index, count, leadingSpace);
}

/// One atomic inline block of a run: a bullet list of a footnote inline
/// group ([MarkdownInlineText.inlineBlocks]), placed on the run's baseline by
/// the baseline of its last line.
///
/// Its width is shrink-to-fit, the smaller of the list's max-content width
/// and the width the line offers, and [topMargin] lies above the list inside
/// the box.
final class _InlineBlockBox extends SingleChildRenderObjectWidget {
  const _InlineBlockBox({required this.topMargin, required Widget super.child});

  /// The space above the list, inside the box.
  final double topMargin;

  @override
  _RenderInlineBlockBox createRenderObject(BuildContext context) =>
      _RenderInlineBlockBox(topMargin);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderInlineBlockBox renderObject,
  ) {
    renderObject.topMargin = topMargin;
  }
}

/// The render box of [_InlineBlockBox].
///
/// It reports, as its baseline, the alphabetic baseline of its child's last
/// line box below [topMargin] ([markdownLastBaselineOf]), and its bottom edge
/// when the child holds no line box, as CSS places an inline block. Its dry
/// baseline is the same line box's, from the child's dry layouts
/// ([markdownDryLastBaselineOf]): [RenderBox] keeps a box's dry and laid-out
/// baselines in one cache keyed by the constraints, so the paragraph that
/// lays the box out reads whichever of the two it asked for first.
final class _RenderInlineBlockBox extends RenderBox
    with RenderObjectWithChildMixin<RenderBox>
    implements MarkdownInlineBlockBox {
  _RenderInlineBlockBox(this._topMargin);

  double _topMargin;
  double get topMargin => _topMargin;
  set topMargin(double value) {
    if (value == _topMargin) {
      return;
    }
    _topMargin = value;
    markNeedsLayout();
  }

  /// The width the child is laid out at under [constraints]: its max-content
  /// width, at most the width offered.
  double _shrinkToFitWidth(RenderBox child, BoxConstraints constraints) {
    final double maxContent = child.getMaxIntrinsicWidth(double.infinity);
    return constraints.constrainWidth(
      math.min(maxContent, constraints.maxWidth),
    );
  }

  BoxConstraints _childConstraints(
    RenderBox child,
    BoxConstraints constraints,
  ) => BoxConstraints.tightFor(width: _shrinkToFitWidth(child, constraints));

  @override
  double computeMinIntrinsicWidth(double height) =>
      child?.getMinIntrinsicWidth(double.infinity) ?? 0.0;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      child?.getMaxIntrinsicWidth(double.infinity) ?? 0.0;

  @override
  double leastWidthFor(double leastTextWidth) {
    final RenderBox? child = this.child;
    return child == null ? 0.0 : markdownLeastWidthOf(child, leastTextWidth);
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _topMargin + (child?.getMinIntrinsicHeight(width) ?? 0.0);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _topMargin + (child?.getMaxIntrinsicHeight(width) ?? 0.0);

  @override
  @protected
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.constrain(Size(0.0, _topMargin));
    }
    final Size childSize = child.getDryLayout(
      _childConstraints(child, constraints),
    );
    return constraints.constrain(
      Size(childSize.width, _topMargin + childSize.height),
    );
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final RenderBox? child = this.child;
    if (child == null) {
      return getDryLayout(constraints).height;
    }
    final double? last = markdownDryLastBaselineOf(
      child,
      _childConstraints(child, constraints),
    );
    return last == null ? getDryLayout(constraints).height : _topMargin + last;
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.constrain(Size(0.0, _topMargin));
      return;
    }
    child.layout(_childConstraints(child, constraints), parentUsesSize: true);
    (child.parentData! as BoxParentData).offset = Offset(0.0, _topMargin);
    size = constraints.constrain(
      Size(child.size.width, _topMargin + child.size.height),
    );
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final RenderBox? child = this.child;
    if (child == null) {
      return size.height;
    }
    final double? last = markdownLastBaselineOf(child);
    return last == null ? size.height : _topMargin + last;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child != null) {
      context.paintChild(
        child,
        offset + (child.parentData! as BoxParentData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final RenderBox? child = this.child;
    if (child == null) {
      return false;
    }
    return result.addWithPaintOffset(
      offset: (child.parentData! as BoxParentData).offset,
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: transformed),
    );
  }
}

/// Internal rich-text widget rendering a list of [MarkdownInlineNode]s while
/// owning and cleanly disposing all created [TapGestureRecognizer]s.
final class MarkdownInlineText extends StatefulWidget {
  /// Creates a [MarkdownInlineText].
  const MarkdownInlineText({
    super.key,
    required this.nodes,
    required this.baseStyle,
    required this.theme,
    required this.delegates,
    required this.urlPolicy,
    this.controller,
    this.textAlign = TextAlign.start,
    this.remoteImagesApproved = false,
    this.onRequestLoadRemoteImages,
    this.environment,
    this.backLinkRun,
    this.inlineBlocks = const <Widget>[],
    this.positionSpan,
    this.resolveHtml = false,
    this.lowercaseAuthorIds = false,
    this.softBreakAsHardBreak = false,
    this.selectionToken,
    this.insideBlockLinkTarget = false,
    this.flowText = false,
    this.flowChrome = FastTextChrome.none,
    this.mayReceiveFloats = false,
  });

  /// Inline AST nodes to render.
  final List<MarkdownInlineNode> nodes;

  /// Inherited base text style for this inline run.
  final TextStyle baseStyle;

  /// Active Markdown visual theme.
  final MarkdownThemeData theme;

  /// Pluggable builders and security delegates.
  final MarkdownBuilderDelegates delegates;

  /// Effective URL policy gating interactive links and images.
  final MarkdownUrlPolicy urlPolicy;

  /// Optional controller for `#anchor` and footnote navigation.
  final MarkdownController? controller;

  /// Horizontal text alignment applied to the paragraph.
  final TextAlign textAlign;

  /// Whether remote images were approved for the current view session.
  final bool remoteImagesApproved;

  /// Callback triggered when the user approves remote images in `ask` mode.
  final VoidCallback? onRequestLoadRemoteImages;

  /// Optional pre-resolved ambient environment hoisted by the enclosing view.
  final MarkdownRenderEnvironment? environment;

  /// The footnote back-links drawn at the end of [nodes], in the same text
  /// run.
  final FootnoteBackLinkRun? backLinkRun;

  /// The bullet lists of a footnote inline group, drawn after [nodes] in the
  /// same text run, each as one atomic inline block, before the
  /// [backLinkRun].
  ///
  /// A space separates [nodes] from the first block, adjacent blocks, and
  /// the last block from the back-links. Each space is an engine-inserted
  /// code unit ([InlineRunTablesBuilder.insertUnit]): it breaks and collapses
  /// as a space in the layout, and no copy, find text, rendered alignment or
  /// semantics label holds it, since rendered text writes a line break there.
  final List<Widget> inlineBlocks;

  /// Optional enclosing block [SourceSpan] invalidating the inline render cache
  /// across position shifts when [nodes] is reused across shifts under
  /// `buildersReadPositionsLate: false`.
  final SourceSpan? positionSpan;

  /// Whether the active document was parsed with `MarkdownOptions.resolveHtml`.
  final bool resolveHtml;

  /// Whether author `id` and `name` attributes are lowercased under the active
  /// document's options (`resolveHtml` with `MarkdownSlugStyle.github`).
  final bool lowercaseAuthorIds;

  /// Whether soft line breaks render as hard line breaks.
  final bool softBreakAsHardBreak;

  /// See `RenderMarkdownParagraph.selectionToken`.
  final Object? selectionToken;

  /// Whether the run is drawn inside a block link target, the one Tab stop
  /// and link node of the HTML `<a>` around its block. A text link here is
  /// that link's own copy: it records no link control, and the widgets
  /// inside it take no focus of their own.
  final bool insideBlockLinkTarget;

  /// Whether the run is drawn by a [MarkdownFlowText], which lays its lines
  /// out beside the run's floated images: [inlineLeafFor] sets it for a run
  /// that holds one.
  final bool flowText;

  /// What the [MarkdownFlowText] draws around the text when [flowText] is
  /// set.
  final FastTextChrome flowChrome;

  /// Whether the run lies in a block that may receive floats from the blocks
  /// before it ([inlineLeafFor] sets it with [flowText]).
  final bool mayReceiveFloats;

  @override
  State<MarkdownInlineText> createState() => _MarkdownInlineTextState();
}

final class _TrackedRecognizer {
  const _TrackedRecognizer(this.key, this.recognizer);

  final String key;
  final TapGestureRecognizer recognizer;
}

/// An atom whose flank waits for the paragraph's text after it.
final class _DeferredFlank {
  _DeferredFlank(this.children, this.before, this.embedding);

  /// The children of the span that holds the atom; the flank marks go in
  /// around it.
  final List<InlineSpan> children;

  /// The context before the atom: +1, -1, or 0 when the direction it is
  /// laid out in decides.
  final int before;

  /// The direction of the inline direction scope the atom sits in, +1 or
  /// -1, which is both its laid-out direction and its rule N1 fallback; 0
  /// when it sits in no scope, where the paragraph's directions decide.
  final int embedding;

  /// The context after the atom, in the same values; it stays 0 when the
  /// atom ends its line, its scope or its paragraph.
  int after = 0;
}

/// One inline direction scope open while a run is built.
final class _OpenDirectionScope {
  _OpenDirectionScope({
    required this.close,
    required this.direction,
    required this.overrides,
    required this.outerContextBefore,
    required this.outerLastStrongLetter,
    required this.outerWaiting,
  });

  /// The token that closes the scope ([DirectionScopeCloses.closeOf]), or
  /// `null` when it closes at the run's end.
  final RawHtmlInlineNode? close;

  /// The scope's direction: +1 or -1.
  final int direction;

  /// Whether the scope overrides its content's direction (a `bdo`).
  final bool overrides;

  /// The context, last strong letter and atoms waiting for their context
  /// after them outside the scope, which closing the scope restores: the
  /// scope is one neutral to the text around it.
  final int outerContextBefore;
  final int outerLastStrongLetter;
  final List<_DeferredFlank>? outerWaiting;
}

final class _InlineBuildAccumulator {
  _InlineBuildAccumulator(
    this.env,
    this.walker, {
    required this.scopeRoot,
    required this.resolveHtml,
    this.atomDirection = 0,
  });

  final MarkdownRenderEnvironment env;
  final DrawnInline walker;
  bool hasWidgetSpan = false;
  bool hasFloatedMedia = false;

  /// The paragraph's inline nodes, over which [directionScopeCloses] pairs
  /// the inline direction scopes; an atom's content is built over the same
  /// paragraph.
  final List<MarkdownInlineNode> scopeRoot;

  /// Whether the paragraph was parsed with `MarkdownOptions.resolveHtml`,
  /// the reading of its tokens.
  final bool resolveHtml;

  /// The direction of the innermost inline direction scope around the atom
  /// whose content this run builds: +1 or -1, or 0 for a paragraph's own run
  /// and for an atom outside every scope.
  final int atomDirection;

  /// The direction the text since the line start gives a neutral after it
  /// under rule N1: +1, -1, or 0 when the paragraph direction decides.
  int contextBefore = 0;

  /// The direction of the last strong letter since the line start, or 0;
  /// rule W7 resolves a European number by it.
  int lastStrongLetter = 0;

  /// The direction of the paragraph's first strong letter, 0 until one is
  /// recorded. Text inside an inline direction scope does not count, as
  /// HTML's `dir=auto` scan skips a `bdi` and an element with a valid `dir`.
  int firstStrongLetter = 0;

  /// The atoms whose flank [finish] settles, in paragraph order.
  List<_DeferredFlank>? _deferred;

  /// The atoms of the innermost open scope, or of the paragraph outside
  /// every scope, whose context after them is not yet known.
  List<_DeferredFlank>? _waiting;

  /// The pairing of the paragraph's inline direction scopes, computed at
  /// the first token that opens one.
  DirectionScopeCloses? _scopeCloses;

  /// The inline direction scopes open at this point of the run, the
  /// innermost last; allocated at the first scope.
  List<_OpenDirectionScope>? _scopes;

  /// The tables of the run being built: its shifts, controls and inserted
  /// code units.
  final InlineRunTablesBuilder tables = InlineRunTablesBuilder();

  /// The direction of the innermost open inline direction scope, or of the
  /// scope around the atom this run builds: +1 or -1, or 0 at the
  /// paragraph's own level.
  int get embedding {
    final List<_OpenDirectionScope>? scopes = _scopes;
    return scopes != null && scopes.isNotEmpty
        ? scopes.last.direction
        : atomDirection;
  }

  /// The direction of the innermost inline direction scope this run opened
  /// and has not closed yet, or `null` when none is open: the
  /// [Directionality] an inline widget built here reads.
  TextDirection? get scopeTextDirection {
    final List<_OpenDirectionScope>? scopes = _scopes;
    if (scopes == null || scopes.isEmpty) {
      return null;
    }
    return scopes.last.direction < 0 ? TextDirection.rtl : TextDirection.ltr;
  }

  /// Whether the innermost open scope overrides its content's direction.
  bool get overrides {
    final List<_OpenDirectionScope>? scopes = _scopes;
    return scopes != null && scopes.isNotEmpty && scopes.last.overrides;
  }

  bool get _inScope {
    final List<_OpenDirectionScope>? scopes = _scopes;
    return scopes != null && scopes.isNotEmpty;
  }

  /// The direction the text at this point is laid out in: +1 or -1. Inside
  /// an inline direction scope it is the scope's.
  int get laidOutDirection {
    final int scoped = embedding;
    if (scoped != 0) {
      return scoped;
    }
    return env.textDirection == TextDirection.rtl ? -1 : 1;
  }

  /// The direction GitHub's `dir="auto"` gives the paragraph: its first
  /// strong letter's, else the direction the paragraph is laid out in.
  int get paragraphDirection => firstStrongLetter != 0
      ? firstStrongLetter
      : (env.textDirection == TextDirection.rtl ? -1 : 1);

  void recordText(String text) {
    if (text.isEmpty) {
      return;
    }
    _recordBidiText(text);
  }

  void recordLineBreak() {
    resolveAfter(0);
    contextBefore = 0;
    lastStrongLetter = 0;
  }

  void recordVisibleAtom({String? bidiText}) {
    if (bidiText != null && bidiText.isNotEmpty) {
      _recordBidiText(bidiText);
    }
  }

  /// Records the content of an atom that [child] built at this point: its
  /// first strong letter is the paragraph's when the paragraph has none
  /// yet and the atom sits in no scope, as GitHub's `dir="auto"` reads the
  /// text inside a `kbd` or `abbr`. The content stays out of the neutral
  /// context, since the atom is one neutral in the layout.
  void recordAtomContent(_InlineBuildAccumulator child) {
    if (firstStrongLetter == 0 && !_inScope) {
      firstStrongLetter = child.firstStrongLetter;
    }
  }

  /// Holds [atom] in a span whose flank [finish] settles, with [before] as
  /// the context before it and the next recorded context as the context after
  /// it.
  InlineSpan defer(WidgetSpan atom, int before) {
    final List<InlineSpan> children = <InlineSpan>[atom];
    final _DeferredFlank flank = _DeferredFlank(children, before, embedding);
    (_deferred ??= <_DeferredFlank>[]).add(flank);
    (_waiting ??= <_DeferredFlank>[]).add(flank);
    return TextSpan(children: children);
  }

  /// Sets [context] as the context after every atom still waiting for one.
  void resolveAfter(int context) {
    final List<_DeferredFlank>? waiting = _waiting;
    if (waiting == null || waiting.isEmpty) {
      return;
    }
    for (final _DeferredFlank flank in waiting) {
      flank.after = context;
    }
    waiting.clear();
  }

  /// Opens the inline direction scope [token] opens, if it opens one: adds
  /// its isolate control, and the override control of a `bdo`, to [out]
  /// through [InlineRunTablesBuilder.insertUnit], and starts the scope's
  /// own context.
  ///
  /// The paragraph's pairing ([directionScopeCloses]) is computed at the
  /// first token that opens a scope, so a paragraph with none never
  /// computes it. An `auto` scope takes its content's first strong
  /// direction ([scopeFirstStrong]), else the view's direction; a `bdo` with
  /// no valid `dir` takes the direction around it.
  void openDirectionScopeAt(RawHtmlInlineNode token, List<InlineSpan> out) {
    DirectionScopeCloses? closes = _scopeCloses;
    if (closes == null) {
      if (inlineDirectionScopeOfToken(token.html, resolveHtml: resolveHtml) ==
          null) {
        return;
      }
      closes = _scopeCloses = directionScopeCloses(
        scopeRoot,
        resolveHtml: resolveHtml,
      );
    }
    final InlineDirectionScope? scope = closes.scopeOf(token);
    if (scope == null) {
      return;
    }
    final int direction = switch (scope.direction) {
      HtmlDirection.ltr => 1,
      HtmlDirection.rtl => -1,
      HtmlDirection.none => laidOutDirection,
      HtmlDirection.auto => switch (scopeFirstStrong(
        scopeRoot,
        token,
        resolveHtml: resolveHtml,
      )) {
        0 => env.textDirection == TextDirection.rtl ? -1 : 1,
        final int strong => strong,
      },
    };
    final bool overrides =
        scope.kind == InlineDirectionScopeKind.isolateOverride;
    out.add(tables.insertUnit(direction < 0 ? 0x2067 : 0x2066));
    if (overrides) {
      out.add(tables.insertUnit(direction < 0 ? 0x202E : 0x202D));
    }
    (_scopes ??= <_OpenDirectionScope>[]).add(
      _OpenDirectionScope(
        close: closes.closeOf(token),
        direction: direction,
        overrides: overrides,
        outerContextBefore: contextBefore,
        outerLastStrongLetter: lastStrongLetter,
        outerWaiting: _waiting,
      ),
    );
    _waiting = null;
    contextBefore = 0;
    lastStrongLetter = 0;
  }

  /// Closes, at [token], every open scope the pairing closes there, the
  /// innermost first, adding each one's controls to [out]. A scope opened
  /// after one of them and still open closes with it.
  void closeDirectionScopesAt(RawHtmlInlineNode token, List<InlineSpan> out) {
    final List<_OpenDirectionScope>? scopes = _scopes;
    if (scopes == null || scopes.isEmpty) {
      return;
    }
    int at = 0;
    while (at < scopes.length && !identical(scopes[at].close, token)) {
      at++;
    }
    while (scopes.length > at) {
      _closeInnermostScope(out);
    }
  }

  /// Closes every scope still open, at the end of the run, and returns
  /// [spans] with their controls after it.
  List<InlineSpan> closeAllDirectionScopes(List<InlineSpan> spans) {
    final List<_OpenDirectionScope>? scopes = _scopes;
    if (scopes == null || scopes.isEmpty) {
      return spans;
    }
    final List<InlineSpan> out = List<InlineSpan>.of(spans);
    while (scopes.isNotEmpty) {
      _closeInnermostScope(out);
    }
    return out;
  }

  /// Closes the innermost open scope: the atoms inside it still waiting take
  /// the scope's direction as the context after them, as an isolating run
  /// ends on its embedding direction (rule X10), its pop controls go into
  /// [out], and the context outside it is restored, so the scope counts as
  /// one neutral to the text around it.
  void _closeInnermostScope(List<InlineSpan> out) {
    final _OpenDirectionScope scope = _scopes!.removeLast();
    resolveAfter(scope.direction);
    if (scope.overrides) {
      out.add(tables.insertUnit(0x202C));
    }
    out.add(tables.insertUnit(0x2069));
    _waiting = scope.outerWaiting;
    contextBefore = scope.outerContextBefore;
    lastStrongLetter = scope.outerLastStrongLetter;
  }

  /// Settles every deferred flank once the paragraph's last inline is
  /// built; the paragraph end is the context after the atoms still
  /// waiting. Rule N1 gives an atom its neighbours' direction when they
  /// agree and its fallback otherwise, and the atom is flanked when that
  /// opposes the direction it is laid out in. Outside every scope the
  /// fallback is the paragraph direction and the laid-out direction the
  /// paragraph's; inside a scope both are the scope's.
  void finish() {
    final List<_DeferredFlank>? deferred = _deferred;
    if (deferred == null) {
      return;
    }
    _deferred = null;
    _waiting = null;
    final int paragraph = paragraphDirection;
    final int laidOut = env.textDirection == TextDirection.rtl ? -1 : 1;
    for (final _DeferredFlank flank in deferred) {
      final int fallback = flank.embedding != 0 ? flank.embedding : paragraph;
      final int laid = flank.embedding != 0 ? flank.embedding : laidOut;
      final int before = flank.before != 0 ? flank.before : fallback;
      final int after = flank.after != 0 ? flank.after : fallback;
      final int direction = before == after ? before : fallback;
      if (direction != laid) {
        final int mark = direction < 0 ? 0x200F : 0x200E;
        flank.children
          ..insert(0, tables.insertUnit(mark))
          ..add(tables.insertUnit(mark));
      }
    }
  }

  void _recordBidiText(String text) {
    if (firstStrongLetter == 0 && !_inScope) {
      firstStrongLetter = firstStrongDirectionIn(text);
    }
    final List<_DeferredFlank>? waiting = _waiting;
    if (waiting != null && waiting.isNotEmpty) {
      final int? after = _leadingContext(text);
      if (after != null) {
        resolveAfter(after);
      }
    }
    // The last code point with a neutral context, and the last strong
    // letter at or before it.
    int context = 0;
    int strong = 0;
    for (int i = text.length; i > 0;) {
      int cp = text.codeUnitAt(--i);
      if (cp >= 0xDC00 && cp <= 0xDFFF && i > 0) {
        final int high = text.codeUnitAt(i - 1);
        if (high >= 0xD800 && high <= 0xDBFF) {
          cp = 0x10000 + ((high - 0xD800) << 10) + (cp - 0xDC00);
          i--;
        }
      }
      if (context == 0) {
        context = neutralContextDirection(cp);
        if (context == 0) {
          continue;
        }
      }
      strong = firstStrongDirection(cp);
      if (strong != 0) {
        break;
      }
    }
    if (context == 0) {
      return;
    }
    if (strong == 0) {
      strong = lastStrongLetter;
    }
    contextBefore = _resolvedContext(context, strong);
    lastStrongLetter = strong;
  }

  /// The context the start of [text] gives the atoms waiting before it, or
  /// null when no code point in [text] has a neutral context.
  int? _leadingContext(String text) {
    for (int i = 0; i < text.length; i++) {
      int cp = text.codeUnitAt(i);
      if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.length) {
        final int low = text.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
          i++;
        }
      }
      final int context = neutralContextDirection(cp);
      if (context != 0) {
        return _resolvedContext(context, lastStrongLetter);
      }
    }
    return null;
  }
}

/// [context] as rule N1 reads it: a European number takes the direction of
/// [strongBefore], the last strong letter before it, by rule W7 (an L makes
/// it L, an R or AL leaves it a number that counts as R), and 0, the
/// paragraph direction, when there is none.
int _resolvedContext(int context, int strongBefore) =>
    context == neutralContextEuropeanNumber ? strongBefore : context;

/// [span], an atom the layout holds as one neutral U+FFFC, flanked so it
/// lands where GitHub draws it.
///
/// Rule N1 resolves the atom from both neighbours: the context before it
/// and the context after it, each the direction of the nearest code point
/// with a neutral context (an Arabic number counting as R, a European number
/// resolved by rule W7) or the fallback at a line, scope or paragraph end.
/// When the neighbours agree, the atom takes their direction, and otherwise
/// the fallback: outside every inline direction scope the paragraph
/// direction, which is GitHub's `dir="auto"` (the first strong letter, else
/// the laid-out direction), and inside one the scope's direction. The atom
/// is flanked with U+200F or U+200E when that direction opposes the one it
/// is laid out in. When the fallback is known to be the laid-out direction
/// and the context before the atom does not oppose it, no flank can follow
/// and the atom is returned as it is; otherwise it waits for
/// [_InlineBuildAccumulator.finish]. Inside a scope that overrides its
/// content the override sets the atom's direction, and it is never flanked.
InlineSpan _flankVisibleWidgetSpan(
  WidgetSpan span,
  _InlineBuildAccumulator acc,
) {
  final int laidOut = acc.laidOutDirection;
  final int before = acc.contextBefore;
  final InlineSpan out =
      acc.overrides ||
          ((acc.embedding != 0 || acc.firstStrongLetter == laidOut) &&
              before != -laidOut)
      ? span
      : acc.defer(span, before);
  acc.recordVisibleAtom();
  return out;
}

/// [child], an inline widget's content, under the [Directionality] of the
/// innermost inline direction scope [acc] holds open, or as it is outside
/// every scope, where the ambient direction is already the block's.
Widget _directedAtomChild(Widget child, _InlineBuildAccumulator acc) {
  final TextDirection? direction = acc.scopeTextDirection;
  return direction == null
      ? child
      : Directionality(textDirection: direction, child: child);
}

enum _InlineHtmlStyleTag {
  underline,
  strikethrough,
  strong,
  emphasis,
  cite,
  dfn,
  small,
  quote,
  code,
  samp,
  variable,
  highlight,
}

int _debugInlineHtmlStyleSteps = 0;

/// Number of styles the inline HTML style tags of drawn paragraphs built,
/// and halvings the searches for the earliest open tag of a kind made, in
/// assert-enabled builds since the most recent
/// [debugResetInlineHtmlStyleSteps] call.
@visibleForTesting
int get debugInlineHtmlStyleSteps => _debugInlineHtmlStyleSteps;

/// Resets [debugInlineHtmlStyleSteps] to `0`.
@visibleForTesting
void debugResetInlineHtmlStyleSteps() {
  _debugInlineHtmlStyleSteps = 0;
}

void _countInlineHtmlStyleSteps([int delta = 1]) {
  assert(() {
    _debugInlineHtmlStyleSteps += delta;
    return true;
  }());
}

/// One tag of an [_InlineHtmlStyleStack].
final class _InlineHtmlStyleLevel {
  _InlineHtmlStyleLevel(this.tag, this.order, this.previous);

  final _InlineHtmlStyleTag tag;

  /// When the tag opened: a level opened later has a larger order.
  final int order;

  /// A level of the same kind opened before this one, no earlier than the
  /// latest one opened before it that is still open; while this one is open,
  /// that latest one when this one opened.
  _InlineHtmlStyleLevel? previous;

  /// Whether no closing tag has closed the tag yet.
  bool open = true;

  /// The style inside this tag while it changes the style of the levels
  /// opened before it, or null while it leaves that style as it is.
  TextStyle? style;

  /// The nearest levels opened before and after this one that keep a style,
  /// while this one keeps a style.
  _InlineHtmlStyleLevel? below;
  _InlineHtmlStyleLevel? above;

  /// For each kind of tag, a level of that kind opened before this one, no
  /// earlier than the latest such level still open, or null when none of
  /// that kind opened before it is open; set while this one keeps a style.
  List<_InlineHtmlStyleLevel?>? before;
}

/// The raw HTML style tags open in one run of inlines, and the style a node
/// among them is drawn in.
///
/// A node is drawn in the style that applying the style of every open tag
/// to [base] gives, the earliest opened first. Which tag opens and which
/// tag a closing tag closes is the run's [RawTagScope]'s decision: the stack
/// opens and closes the tag the scope names, and keeps only the style each
/// open tag gives. Only a tag that
/// changes the style of the tags opened before it keeps a style; one that
/// leaves that style as it is keeps none. So a node takes the style of the
/// latest tag that keeps one without walking the open tags, and closing a
/// tag that keeps none changes no style. Closing a tag that keeps one
/// builds the styles after it again from the style before it: the tags
/// between two that keep a style are checked once per kind against the
/// style there, and the walk stops at the first tag whose style comes out
/// as it was, as every tag after it then builds what it built before.
final class _InlineHtmlStyleStack {
  _InlineHtmlStyleStack(this.base, this._apply);

  /// The style outside every tag.
  final TextStyle base;

  final TextStyle Function(TextStyle current, _InlineHtmlStyleTag tag) _apply;

  /// The open levels of each kind of tag, the earliest opened first.
  final List<List<_InlineHtmlStyleLevel>> _open =
      List<List<_InlineHtmlStyleLevel>>.generate(
        _InlineHtmlStyleTag.values.length,
        (_) => <_InlineHtmlStyleLevel>[],
      );

  /// The latest opened level that keeps a style.
  _InlineHtmlStyleLevel? _top;

  /// The style of the content inside every open tag.
  TextStyle get style => _top?.style ?? base;

  /// Opens [opened], the tag the run's [RawTagScope] just pushed.
  void push(RawOpenTag opened) {
    final _InlineHtmlStyleTag tag = _styleTagOf(opened.kind);
    final TextStyle current = style;
    final List<_InlineHtmlStyleLevel> open = _open[tag.index];
    final _InlineHtmlStyleLevel level = _InlineHtmlStyleLevel(
      tag,
      opened.order,
      open.isEmpty ? null : open.last,
    );
    final TextStyle built = _build(current, tag);
    if (built != current) {
      level
        ..style = built
        ..before = <_InlineHtmlStyleLevel?>[
          for (final List<_InlineHtmlStyleLevel> kind in _open)
            kind.isEmpty ? null : kind.last,
        ];
      _link(level, _top, null);
    }
    open.add(level);
  }

  /// Closes [closed], the tag the run's [RawTagScope] just popped, which
  /// is the latest opened open tag of its kind.
  void pop(RawOpenTag closed) {
    final List<_InlineHtmlStyleLevel> open =
        _open[_styleTagOf(closed.kind).index];
    assert(
      open.isNotEmpty && open.last.order == closed.order,
      'the scope pops the latest open tag of a kind',
    );
    final _InlineHtmlStyleLevel level = open.removeLast()..open = false;
    if (level.style != null) {
      final _InlineHtmlStyleLevel? below = level.below;
      final _InlineHtmlStyleLevel? above = level.above;
      _unlink(level);
      _rebuild(below, above);
    }
  }

  /// The style tag of the opening kind [kind] a [RawTagScope] pushes.
  static _InlineHtmlStyleTag _styleTagOf(RawInlineDirectiveKind kind) =>
      switch (kind) {
        RawInlineDirectiveKind.openUnderline => _InlineHtmlStyleTag.underline,
        RawInlineDirectiveKind.openStrikethrough =>
          _InlineHtmlStyleTag.strikethrough,
        RawInlineDirectiveKind.openStrong => _InlineHtmlStyleTag.strong,
        RawInlineDirectiveKind.openEmphasis => _InlineHtmlStyleTag.emphasis,
        RawInlineDirectiveKind.openCite => _InlineHtmlStyleTag.cite,
        RawInlineDirectiveKind.openDfn => _InlineHtmlStyleTag.dfn,
        RawInlineDirectiveKind.openSmall => _InlineHtmlStyleTag.small,
        RawInlineDirectiveKind.openQuote => _InlineHtmlStyleTag.quote,
        RawInlineDirectiveKind.openCode => _InlineHtmlStyleTag.code,
        RawInlineDirectiveKind.openSamp => _InlineHtmlStyleTag.samp,
        RawInlineDirectiveKind.openVar => _InlineHtmlStyleTag.variable,
        RawInlineDirectiveKind.openHighlight => _InlineHtmlStyleTag.highlight,
        _ => throw ArgumentError.value(kind, 'kind', 'opens no style tag'),
      };

  TextStyle _build(TextStyle current, _InlineHtmlStyleTag tag) {
    _countInlineHtmlStyleSteps();
    return _apply(current, tag);
  }

  /// Builds the styles of the levels opened after [owner] (or of every
  /// level, when null) again, where [next] is the first of them that keeps
  /// a style.
  void _rebuild(_InlineHtmlStyleLevel? owner, _InlineHtmlStyleLevel? next) {
    TextStyle current = owner?.style ?? base;
    while (true) {
      // Every level opened after `owner` and before `next` left the style
      // before it as it was.
      final (_InlineHtmlStyleLevel, TextStyle)? changed = _firstChanging(
        current,
        owner?.order ?? -1,
        next,
      );
      if (changed != null) {
        final (_InlineHtmlStyleLevel level, TextStyle built) = changed;
        level
          ..style = built
          ..before = <_InlineHtmlStyleLevel?>[
            for (final List<_InlineHtmlStyleLevel> kind in _open)
              _latestOpenedBefore(kind, level.order),
          ];
        _link(level, owner, next);
        owner = level;
        current = built;
        continue;
      }
      final _InlineHtmlStyleLevel? level = next;
      if (level == null) {
        return;
      }
      final TextStyle built = _build(current, level.tag);
      if (built == level.style) {
        return;
      }
      next = level.above;
      if (built == current) {
        _unlink(level);
      } else {
        level.style = built;
        owner = level;
        current = built;
      }
    }
  }

  /// The earliest open level opened after [from] and before [next] (or
  /// before none, when null) whose tag changes [current], with the style it
  /// builds, or null when none does. Only levels that keep no style are open
  /// between the two.
  (_InlineHtmlStyleLevel, TextStyle)? _firstChanging(
    TextStyle current,
    int from,
    _InlineHtmlStyleLevel? next,
  ) {
    _InlineHtmlStyleLevel? first;
    TextStyle? firstStyle;
    for (int kind = 0; kind < _open.length; kind++) {
      final List<_InlineHtmlStyleLevel> open = _open[kind];
      if (open.isEmpty || open.last.order <= from) {
        continue;
      }
      if (next != null && open.last.order >= next.order) {
        final _InlineHtmlStyleLevel? latest = _latestOpenBefore(next, kind);
        if (latest == null || latest.order <= from) {
          continue;
        }
      }
      final TextStyle built = _build(current, open.last.tag);
      if (built == current) {
        continue;
      }
      final _InlineHtmlStyleLevel level = open[_firstOpenedAfter(open, from)];
      if (first == null || level.order < first.order) {
        first = level;
        firstStyle = built;
      }
    }
    return first == null ? null : (first, firstStyle!);
  }

  /// The latest open level of [kind] opened before [level], which keeps a
  /// style, or null when none is open.
  static _InlineHtmlStyleLevel? _latestOpenBefore(
    _InlineHtmlStyleLevel level,
    int kind,
  ) {
    final List<_InlineHtmlStyleLevel?> before = level.before!;
    _InlineHtmlStyleLevel? latest = before[kind];
    while (latest != null && !latest.open) {
      _countInlineHtmlStyleSteps();
      latest = latest.previous;
    }
    // Each closed level passed now names the open level found.
    _InlineHtmlStyleLevel? passed = before[kind];
    while (passed != null && !passed.open) {
      final _InlineHtmlStyleLevel? earlier = passed.previous;
      passed.previous = latest;
      passed = earlier;
    }
    before[kind] = latest;
    return latest;
  }

  /// The latest level of [open] opened before [order], or null when none
  /// is.
  static _InlineHtmlStyleLevel? _latestOpenedBefore(
    List<_InlineHtmlStyleLevel> open,
    int order,
  ) {
    final int after = open.isEmpty || open.last.order < order
        ? open.length
        : _firstOpenedAfter(open, order - 1);
    return after == 0 ? null : open[after - 1];
  }

  /// The index of the earliest level of [open] opened after [from], one of
  /// which is.
  static int _firstOpenedAfter(List<_InlineHtmlStyleLevel> open, int from) {
    int lo = 0;
    int hi = open.length - 1;
    while (lo < hi) {
      _countInlineHtmlStyleSteps();
      final int mid = (lo + hi) >> 1;
      if (open[mid].order > from) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  /// Makes [level] keep its style between [below] and [above].
  void _link(
    _InlineHtmlStyleLevel level,
    _InlineHtmlStyleLevel? below,
    _InlineHtmlStyleLevel? above,
  ) {
    level
      ..below = below
      ..above = above;
    below?.above = level;
    if (above == null) {
      _top = level;
    } else {
      above.below = level;
    }
  }

  /// Makes [level] keep no style.
  void _unlink(_InlineHtmlStyleLevel level) {
    final _InlineHtmlStyleLevel? below = level.below;
    final _InlineHtmlStyleLevel? above = level.above;
    below?.above = above;
    if (above == null) {
      _top = below;
    } else {
      above.below = below;
    }
    level
      ..style = null
      ..below = null
      ..above = null
      ..before = null;
  }
}

final class _MarkdownInlineTextState extends State<MarkdownInlineText> {
  List<_TrackedRecognizer> _recognizers = const <_TrackedRecognizer>[];
  final List<TapGestureRecognizer> _retiredRecognizers =
      <TapGestureRecognizer>[];
  bool _postFrameCleanupScheduled = false;

  Widget? _cachedRichText;
  List<MarkdownInlineNode>? _cachedNodes;
  TextStyle? _cachedBaseStyle;
  MarkdownThemeData? _cachedTheme;
  MarkdownBuilderDelegates? _cachedDelegates;
  MarkdownUrlPolicy? _cachedUrlPolicy;
  MarkdownController? _cachedController;
  TextAlign? _cachedTextAlign;
  bool? _cachedRemoteImagesApproved;
  VoidCallback? _cachedOnRequestLoadRemoteImages;
  MarkdownRenderEnvironment? _cachedEnvironment;
  SourceSpan? _cachedPositionSpan;
  bool? _cachedResolveHtml;
  bool? _cachedLowercaseAuthorIds;
  bool? _cachedSoftBreakAsHardBreak;
  bool? _cachedInsideBlockLinkTarget;
  Object? _cachedSelectionToken;
  bool? _cachedFlowText;
  FastTextChrome? _cachedFlowChrome;
  bool? _cachedMayReceiveFloats;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.environment == null) {
      _cachedRichText = null;
    }
  }

  @override
  void dispose() {
    for (final _TrackedRecognizer entry in _recognizers) {
      entry.recognizer.dispose();
    }
    _recognizers = const <_TrackedRecognizer>[];
    _disposeRetiredRecognizers();
    _cachedRichText = null;
    super.dispose();
  }

  void _disposeRetiredRecognizers() {
    for (final TapGestureRecognizer recognizer in _retiredRecognizers) {
      recognizer.dispose();
    }
    _retiredRecognizers.clear();
  }

  void _scheduleRetiredCleanup() {
    if (_retiredRecognizers.isEmpty || _postFrameCleanupScheduled) {
      return;
    }
    _postFrameCleanupScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _postFrameCleanupScheduled = false;
      if (mounted) {
        _disposeRetiredRecognizers();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownRenderEnvironment env =
        widget.environment ?? MarkdownRenderEnvironment.resolve(context);
    final FootnoteBackLinkRun? backLinkRun = widget.backLinkRun;
    final List<Widget> inlineBlocks = widget.inlineBlocks;
    final bool appendsAfterNodes =
        backLinkRun != null || inlineBlocks.isNotEmpty;

    final Widget? cached = _cachedRichText;
    if (!appendsAfterNodes &&
        cached != null &&
        identical(widget.nodes, _cachedNodes) &&
        widget.baseStyle == _cachedBaseStyle &&
        widget.theme == _cachedTheme &&
        widget.delegates == _cachedDelegates &&
        widget.urlPolicy == _cachedUrlPolicy &&
        identical(widget.controller, _cachedController) &&
        widget.textAlign == _cachedTextAlign &&
        widget.remoteImagesApproved == _cachedRemoteImagesApproved &&
        widget.onRequestLoadRemoteImages == _cachedOnRequestLoadRemoteImages &&
        env == _cachedEnvironment &&
        widget.positionSpan == _cachedPositionSpan &&
        widget.resolveHtml == _cachedResolveHtml &&
        widget.lowercaseAuthorIds == _cachedLowercaseAuthorIds &&
        widget.softBreakAsHardBreak == _cachedSoftBreakAsHardBreak &&
        widget.insideBlockLinkTarget == _cachedInsideBlockLinkTarget &&
        identical(widget.selectionToken, _cachedSelectionToken) &&
        widget.flowText == _cachedFlowText &&
        widget.flowChrome == _cachedFlowChrome &&
        widget.mayReceiveFloats == _cachedMayReceiveFloats) {
      return cached;
    }

    Map<String, List<TapGestureRecognizer>>? pool;
    if (_recognizers.isNotEmpty) {
      pool = <String, List<TapGestureRecognizer>>{};
      for (final _TrackedRecognizer entry in _recognizers) {
        pool
            .putIfAbsent(entry.key, () => <TapGestureRecognizer>[])
            .add(entry.recognizer);
      }
    }
    final List<_TrackedRecognizer> nextRecognizers = <_TrackedRecognizer>[];
    final _InlineBuildAccumulator acc = _InlineBuildAccumulator(
      env,
      DrawnInline(
        resolveHtml: widget.resolveHtml,
        softBreakAsHardBreak: widget.softBreakAsHardBreak,
      ),
      scopeRoot: widget.nodes,
      resolveHtml: widget.resolveHtml,
    );
    final TextStyle effectiveStyle = env.resolveTextStyle(widget.baseStyle);

    final List<InlineSpan> spans = acc.closeAllDirectionScopes(
      _buildInlines(
        context,
        widget.nodes,
        effectiveStyle,
        parentIndex: null,
        linkRecognizer: null,
        isLink: false,
        recognizerPool: pool,
        nextRecognizers: nextRecognizers,
        acc: acc,
      ),
    );
    acc.finish();
    final List<InlineSpan> effectiveSpans;
    if (!appendsAfterNodes) {
      effectiveSpans = spans;
    } else {
      effectiveSpans = List<InlineSpan>.of(spans);
      if (inlineBlocks.isNotEmpty) {
        _appendInlineBlocks(
          effectiveSpans,
          inlineBlocks,
          effectiveStyle,
          afterText: widget.nodes.isNotEmpty,
          beforeBackLinks: backLinkRun != null,
          acc: acc,
        );
      }
      if (backLinkRun != null) {
        effectiveSpans.addAll(
          _footnoteBackLinkSpans(
            backLinkRun,
            effectiveStyle,
            recognizerPool: pool,
            nextRecognizers: nextRecognizers,
            acc: acc,
          ),
        );
      }
    }

    if (pool != null) {
      for (final List<TapGestureRecognizer> unused in pool.values) {
        _retiredRecognizers.addAll(unused);
      }
    }
    _recognizers = nextRecognizers.isEmpty
        ? const <_TrackedRecognizer>[]
        : nextRecognizers;
    _scheduleRetiredCleanup();

    final TextSpan baseSpan = TextSpan(
      style: effectiveStyle,
      children: effectiveSpans,
    );
    final InlineRunTables tables = acc.tables.resolve(
      baseSpan,
      holdsPlaceholders: acc.hasWidgetSpan,
    );
    final Widget built = inlineRunLeafOf(
      baseSpan,
      tables,
      hasWidgetSpan: acc.hasWidgetSpan,
      hasRecognizers: nextRecognizers.isNotEmpty,
      flowText: widget.flowText,
      theme: widget.theme,
      controller: widget.controller,
      resolveHtml: widget.resolveHtml,
      env: env,
      textAlign: widget.textAlign,
      selectionToken: widget.selectionToken,
      flowChrome: widget.flowChrome,
      mayReceiveFloats: widget.mayReceiveFloats,
    );
    _cachedRichText = appendsAfterNodes ? null : built;
    _cachedNodes = widget.nodes;
    _cachedBaseStyle = widget.baseStyle;
    _cachedTheme = widget.theme;
    _cachedDelegates = widget.delegates;
    _cachedUrlPolicy = widget.urlPolicy;
    _cachedController = widget.controller;
    _cachedTextAlign = widget.textAlign;
    _cachedRemoteImagesApproved = widget.remoteImagesApproved;
    _cachedOnRequestLoadRemoteImages = widget.onRequestLoadRemoteImages;
    _cachedEnvironment = env;
    _cachedPositionSpan = widget.positionSpan;
    _cachedResolveHtml = widget.resolveHtml;
    _cachedLowercaseAuthorIds = widget.lowercaseAuthorIds;
    _cachedSoftBreakAsHardBreak = widget.softBreakAsHardBreak;
    _cachedInsideBlockLinkTarget = widget.insideBlockLinkTarget;
    _cachedSelectionToken = widget.selectionToken;
    _cachedFlowText = widget.flowText;
    _cachedFlowChrome = widget.flowChrome;
    _cachedMayReceiveFloats = widget.mayReceiveFloats;
    return built;
  }

  /// Returns the pooled tap recognizer for [key], or a new one, calling
  /// [onTap] on a pointer tap.
  ///
  /// With [announced] `false` it follows the tap through `onTapUp`, so the
  /// span's semantics node carries no tap and no link flag of its own: the
  /// node of the block link target around the paragraph is the link's one
  /// node.
  TapGestureRecognizer _acquireRecognizer(
    String key,
    VoidCallback onTap,
    Map<String, List<TapGestureRecognizer>>? pool,
    List<_TrackedRecognizer> nextRecognizers, {
    bool announced = true,
  }) {
    final List<TapGestureRecognizer>? bucket = pool?[key];
    final TapGestureRecognizer recognizer =
        (bucket != null && bucket.isNotEmpty)
        ? bucket.removeAt(0)
        : TapGestureRecognizer();
    if (announced) {
      recognizer
        ..onTapUp = null
        ..onTap = onTap;
    } else {
      recognizer
        ..onTap = null
        ..onTapUp = (TapUpDetails _) => onTap();
    }
    nextRecognizers.add(_TrackedRecognizer(key, recognizer));
    return recognizer;
  }

  static bool _containsVisualMediaInline(
    List<MarkdownInlineNode> nodes, {
    required bool resolveHtml,
  }) {
    for (final MarkdownInlineNode node in nodes) {
      if (_nodeContainsVisualMedia(node, resolveHtml: resolveHtml)) {
        return true;
      }
    }
    return false;
  }

  static bool _nodeContainsVisualMedia(
    MarkdownInlineNode node, {
    required bool resolveHtml,
  }) {
    return switch (node) {
      ImageNode() || PictureInlineNode() => true,
      RawHtmlInlineNode(:final String html) =>
        tryParseHtmlImageTag(html, resolveHtml: resolveHtml) != null,
      EmphasisNode(:final List<MarkdownInlineNode> children) ||
      StrongNode(:final List<MarkdownInlineNode> children) ||
      StrikethroughNode(:final List<MarkdownInlineNode> children) ||
      HighlightNode(:final List<MarkdownInlineNode> children) ||
      SubscriptNode(:final List<MarkdownInlineNode> children) ||
      SuperscriptNode(:final List<MarkdownInlineNode> children) ||
      LinkNode(:final List<MarkdownInlineNode> children) ||
      KbdInlineNode(:final List<MarkdownInlineNode> children) ||
      AbbrInlineNode(
        :final List<MarkdownInlineNode> children,
      ) => _containsVisualMediaInline(children, resolveHtml: resolveHtml),
      TextNode() ||
      SoftBreakNode() ||
      HardBreakNode() ||
      InlineBreakNode() ||
      CodeSpanNode() ||
      MathInlineNode() ||
      FootnoteRefNode() ||
      AnchorInlineNode() => false,
    };
  }

  TextStyle _applyLinkUnderline(TextStyle style, bool underlineLinkText) {
    if (!underlineLinkText) {
      return style;
    }
    final Color linkColor = widget.theme.effectiveLinkColor;
    return style.copyWith(
      decoration: _combineDecoration(
        style.decoration,
        TextDecoration.underline,
      ),
      decorationColor: linkColor,
    );
  }

  List<InlineSpan> _buildInlines(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    TextStyle style, {
    int start = 0,
    int? end,
    required int? parentIndex,
    bool ownContext = false,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
    required TapGestureRecognizer? linkRecognizer,
    required bool isLink,
    bool underlineLinkText = false,
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) => _buildInlineFrame(
    context,
    nodes,
    style,
    start: start,
    end: end,
    parentIndex: parentIndex,
    ownContext: ownContext,
    inlineHtmlDepth: inlineHtmlDepth,
    kbdDepth: kbdDepth,
    linkRecognizer: linkRecognizer,
    isLink: isLink,
    underlineLinkText: underlineLinkText,
    recognizerPool: recognizerPool,
    nextRecognizers: nextRecognizers,
    acc: acc,
  ).spans;

  ({List<InlineSpan> spans, bool drewContent}) _buildInlineFrame(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    TextStyle style, {
    int start = 0,
    int? end,
    required int? parentIndex,
    bool ownContext = false,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
    required TapGestureRecognizer? linkRecognizer,
    required bool isLink,
    bool underlineLinkText = false,
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    final int limit = end ?? nodes.length;
    final DrawnInline walker = acc.walker;
    walker.enterList(
      nodes,
      start,
      limit,
      parentIndex: parentIndex,
      ownContext: ownContext,
      inlineHtmlDepth: inlineHtmlDepth,
      kbdDepth: kbdDepth,
    );
    if (start >= limit) {
      final bool drewContent = walker.exitList();
      return (spans: const <InlineSpan>[], drewContent: drewContent);
    }
    final List<InlineSpan> result = <InlineSpan>[];
    _InlineHtmlStyleStack? tagStack;
    final MouseCursor? linkCursor = linkRecognizer != null
        ? SystemMouseCursors.click
        : null;

    for (int i = start; i < limit; i++) {
      final MarkdownInlineNode node = nodes[i];
      final TextStyle activeStyle = tagStack?.style ?? style;
      if (node is RawHtmlInlineNode) {
        final RawInlineDirective directive = walker.readRawTag(node.html);
        acc.openDirectionScopeAt(node, result);
        switch (directive.kind) {
          case RawInlineDirectiveKind.openUnderline:
          case RawInlineDirectiveKind.openStrikethrough:
          case RawInlineDirectiveKind.openStrong:
          case RawInlineDirectiveKind.openEmphasis:
          case RawInlineDirectiveKind.openCite:
          case RawInlineDirectiveKind.openDfn:
          case RawInlineDirectiveKind.openSmall:
          case RawInlineDirectiveKind.openCode:
          case RawInlineDirectiveKind.openSamp:
          case RawInlineDirectiveKind.openVar:
          case RawInlineDirectiveKind.openHighlight:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(walker.pushRawTag(directive)!);
          case RawInlineDirectiveKind.closeUnderline:
          case RawInlineDirectiveKind.closeStrikethrough:
          case RawInlineDirectiveKind.closeStrong:
          case RawInlineDirectiveKind.closeEmphasis:
          case RawInlineDirectiveKind.closeCite:
          case RawInlineDirectiveKind.closeDfn:
          case RawInlineDirectiveKind.closeSmall:
          case RawInlineDirectiveKind.closeCode:
          case RawInlineDirectiveKind.closeSamp:
          case RawInlineDirectiveKind.closeVar:
          case RawInlineDirectiveKind.closeHighlight:
            final RawOpenTag? closed = walker.popRawTag(directive.kind);
            if (closed != null) {
              tagStack!.pop(closed);
            }
          case RawInlineDirectiveKind.openQuote:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(walker.pushRawTag(directive)!);
            result.add(
              TextSpan(
                text: quoteOpenMark,
                style: _applyLinkUnderline(activeStyle, underlineLinkText),
                recognizer: linkRecognizer,
                mouseCursor: linkCursor,
              ),
            );
            acc.recordVisibleAtom();
          case RawInlineDirectiveKind.closeQuote:
            final RawOpenTag? closed = walker.popRawTag(directive.kind);
            if (closed != null) {
              tagStack!.pop(closed);
              result.add(
                TextSpan(
                  text: quoteCloseMark,
                  style: _applyLinkUnderline(activeStyle, underlineLinkText),
                  recognizer: linkRecognizer,
                  mouseCursor: linkCursor,
                ),
              );
              acc.recordVisibleAtom();
            }
          case RawInlineDirectiveKind.openSubscript:
          case RawInlineDirectiveKind.openSuperscript:
            final int? closeIndex = walker.widgetPairCloseAt(i);
            if (closeIndex != null) {
              final bool isSuperscript =
                  directive.kind == RawInlineDirectiveKind.openSuperscript;
              result.add(
                _buildScriptSpan(
                  context,
                  nodes,
                  activeStyle,
                  start: i + 1,
                  end: closeIndex,
                  parentIndex: closeIndex,
                  inlineHtmlDepth: inlineHtmlDepth,
                  kbdDepth: kbdDepth,
                  isSuperscript: isSuperscript,
                  linkRecognizer: linkRecognizer,
                  isLink: isLink,
                  underlineLinkText: underlineLinkText,
                  recognizerPool: recognizerPool,
                  nextRecognizers: nextRecognizers,
                  acc: acc,
                ),
              );
              i = closeIndex;
            }
          case RawInlineDirectiveKind.closeSubscript:
          case RawInlineDirectiveKind.closeSuperscript:
            break;
          case RawInlineDirectiveKind.openAbbr:
            final int? closeIndex = walker.widgetPairCloseAt(i);
            if (closeIndex != null) {
              final String? title = directive.value;
              if (title != null && title.isNotEmpty) {
                result.add(
                  _buildAbbrSpan(
                    context,
                    nodes,
                    activeStyle,
                    title: title,
                    start: i + 1,
                    end: closeIndex,
                    parentIndex: closeIndex,
                    inlineHtmlDepth: inlineHtmlDepth,
                    kbdDepth: kbdDepth,
                    linkRecognizer: linkRecognizer,
                    isLink: isLink,
                    recognizerPool: recognizerPool,
                    nextRecognizers: nextRecognizers,
                    acc: acc,
                  ),
                );
              } else {
                result.addAll(
                  _buildInlines(
                    context,
                    nodes,
                    activeStyle,
                    start: i + 1,
                    end: closeIndex,
                    parentIndex: closeIndex,
                    inlineHtmlDepth: inlineHtmlDepth + 1,
                    kbdDepth: kbdDepth,
                    linkRecognizer: linkRecognizer,
                    isLink: isLink,
                    underlineLinkText: underlineLinkText,
                    recognizerPool: recognizerPool,
                    nextRecognizers: nextRecognizers,
                    acc: acc,
                  ),
                );
              }
              i = closeIndex;
            }
          case RawInlineDirectiveKind.closeAbbr:
            break;
          case RawInlineDirectiveKind.anchor:
            final String? anchorId = rawAnchorDirectiveSlug(
              directive,
              resolveHtml: widget.resolveHtml,
              lowercaseAuthorIds: widget.lowercaseAuthorIds,
            );
            if (anchorId != null && widget.controller != null) {
              // Non-const instance so identity-keyed control resolution
              // distinguishes multiple empty anchor markers in one paragraph.
              // ignore: prefer_const_constructors
              final TextSpan marker = TextSpan(children: const <InlineSpan>[]);
              acc.tables.recordControl(
                marker,
                kind: InlineControlKind.anchor,
                key: anchorId,
                anchorSlugs: <String>[anchorId],
              );
              result.add(marker);
            }
          case RawInlineDirectiveKind.none:
            break;
        }
        // The token at [i] is this one, or the end tag of the widget pair
        // this one opened, whose content the frame drew.
        acc.closeDirectionScopesAt(nodes[i] as RawHtmlInlineNode, result);
        continue;
      }

      result.add(
        _buildInline(
          context,
          nodes,
          i,
          activeStyle,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          underlineLinkText: underlineLinkText,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        ),
      );
    }
    if (walker.hasOpenRawTags) {
      _closeOpenRawTags(
        walker.closeOpenRawTags(),
        tagStack!,
        result,
        linkRecognizer: linkRecognizer,
        linkCursor: linkCursor,
        underlineLinkText: underlineLinkText,
        acc: acc,
      );
    }
    final bool drewContent = walker.exitList();
    return (spans: result, drewContent: drewContent);
  }

  /// Ends, at the end of a list, the raw tags [closed] that no closing tag
  /// closed, the latest opened first, as [RawTagScope.closeAll] answers
  /// them: each one's style ends there, and a `<q>` draws its closing mark
  /// there, in the style inside it, as its closing tag would.
  ///
  /// Styles end only down to the earliest open `<q>`; the list draws
  /// nothing after it, so the styles of the tags opened before it are
  /// left as they are.
  void _closeOpenRawTags(
    List<RawOpenTag> closed,
    _InlineHtmlStyleStack tagStack,
    List<InlineSpan> result, {
    required TapGestureRecognizer? linkRecognizer,
    required MouseCursor? linkCursor,
    required bool underlineLinkText,
    required _InlineBuildAccumulator acc,
  }) {
    int lastQuote = closed.length - 1;
    while (lastQuote >= 0 &&
        closed[lastQuote].kind != RawInlineDirectiveKind.openQuote) {
      lastQuote--;
    }
    for (int i = 0; i <= lastQuote; i++) {
      final RawOpenTag tag = closed[i];
      if (tag.kind == RawInlineDirectiveKind.openQuote) {
        result.add(
          TextSpan(
            text: quoteCloseMark,
            style: _applyLinkUnderline(tagStack.style, underlineLinkText),
            recognizer: linkRecognizer,
            mouseCursor: linkCursor,
          ),
        );
        acc.recordVisibleAtom();
      }
      tagStack.pop(tag);
    }
  }

  _InlineHtmlStyleStack _htmlStyleStack(
    TextStyle base, {
    required bool isLink,
  }) => _InlineHtmlStyleStack(
    base,
    (TextStyle current, _InlineHtmlStyleTag tag) =>
        _applyHtmlTagStyle(current, tag, isLink: isLink),
  );

  /// The style [current] takes inside one open [tag].
  TextStyle _applyHtmlTagStyle(
    TextStyle current,
    _InlineHtmlStyleTag tag, {
    required bool isLink,
  }) {
    switch (tag) {
      case _InlineHtmlStyleTag.underline:
        return current.copyWith(
          decoration: _combineDecoration(
            current.decoration,
            TextDecoration.underline,
          ),
        );
      case _InlineHtmlStyleTag.strikethrough:
        return current.copyWith(
          decoration: _combineDecoration(
            current.decoration,
            TextDecoration.lineThrough,
          ),
        );
      case _InlineHtmlStyleTag.strong:
        return current.copyWith(fontWeight: FontWeight.w700);
      case _InlineHtmlStyleTag.emphasis:
      case _InlineHtmlStyleTag.cite:
      case _InlineHtmlStyleTag.dfn:
      case _InlineHtmlStyleTag.variable:
        return current.copyWith(fontStyle: FontStyle.italic);
      case _InlineHtmlStyleTag.small:
        final double baseSize = current.fontSize ?? widget.theme.fontSize;
        return current.copyWith(
          fontSize: baseSize * widget.theme.chromeMetrics.smallTagFontScale,
        );
      case _InlineHtmlStyleTag.quote:
        return current;
      case _InlineHtmlStyleTag.code:
      case _InlineHtmlStyleTag.samp:
        return inlineCodeRunStyle(
          current,
          widget.theme,
          keepForeground: isLink,
        );
      case _InlineHtmlStyleTag.highlight:
        return widget.theme.resolveHighlightStyle(current);
    }
  }

  InlineSpan _buildInline(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    int index,
    TextStyle style, {
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
    required TapGestureRecognizer? linkRecognizer,
    required bool isLink,
    bool underlineLinkText = false,
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    final MarkdownInlineNode node = nodes[index];
    final DrawnInline walker = acc.walker;
    final MarkdownThemeData theme = widget.theme;
    final MarkdownBuilderDelegates delegates = widget.delegates;
    final MouseCursor? linkCursor = linkRecognizer != null
        ? SystemMouseCursors.click
        : null;

    InlineSpan buildDecoratedChildSpan(
      List<MarkdownInlineNode> children,
      TextStyle childStyle,
    ) {
      if (children.isEmpty) {
        return const TextSpan();
      }
      final bool hasChildMedia =
          underlineLinkText &&
          _containsVisualMediaInline(children, resolveHtml: widget.resolveHtml);
      final TextStyle resolvedStyle = hasChildMedia
          ? childStyle
          : _applyLinkUnderline(childStyle, underlineLinkText);
      return TextSpan(
        style: resolvedStyle,
        children: _buildInlines(
          context,
          children,
          resolvedStyle,
          parentIndex: index,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          underlineLinkText: hasChildMedia,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        ),
      );
    }

    switch (node) {
      case TextNode():
        final String drawn = walker.text(nodes, index);
        if (drawn.isEmpty) {
          return const TextSpan();
        }
        acc.recordText(drawn);
        final TextSpan textSpan = TextSpan(
          text: drawn,
          style: _applyLinkUnderline(style, underlineLinkText),
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
        // The drawn text keeps a tab only inside a raw `<code>` or `<tt>`,
        // which preserves it as code text.
        if (drawn.contains('\t')) {
          acc.tables.recordCodeTabs(textSpan);
        }
        return textSpan;
      case SoftBreakNode():
        final String drawn = walker.softBreak(nodes, index);
        if (drawn.isEmpty) {
          return const TextSpan();
        }
        if (drawn == '\n') {
          acc.recordLineBreak();
          return TextSpan(text: '\n', style: style);
        }
        acc.recordText(drawn);
        return TextSpan(
          text: drawn,
          style: _applyLinkUnderline(style, underlineLinkText),
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
      case HardBreakNode():
      case InlineBreakNode():
        if (!walker.forcedBreak(nodes, index)) {
          return const TextSpan();
        }
        acc.recordLineBreak();
        return TextSpan(text: '\n', style: style);
      case CodeSpanNode():
        final String literal = node.literal;
        if (literal.isEmpty) {
          walker.atom(nonEmpty: false);
          return const TextSpan();
        }
        walker.atom();
        acc.recordVisibleAtom(bidiText: literal);
        final TextStyle codeStyle = _applyLinkUnderline(
          inlineCodeRunStyle(
            style,
            theme,
            keepForeground: linkRecognizer != null,
          ),
          underlineLinkText,
        );
        final TextSpan codeSpan = TextSpan(
          text: literal,
          style: codeStyle,
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
        if (literal.contains('\t')) {
          acc.tables.recordCodeTabs(codeSpan);
        }
        return codeSpan;
      case EmphasisNode():
        return buildDecoratedChildSpan(
          node.children,
          style.copyWith(fontStyle: FontStyle.italic),
        );
      case StrongNode():
        return buildDecoratedChildSpan(
          node.children,
          style.copyWith(fontWeight: FontWeight.w700),
        );
      case StrikethroughNode():
        return buildDecoratedChildSpan(
          node.children,
          style.copyWith(
            decoration: _combineDecoration(
              style.decoration,
              TextDecoration.lineThrough,
            ),
          ),
        );
      case HighlightNode():
        return buildDecoratedChildSpan(
          node.children,
          theme.resolveHighlightStyle(style),
        );
      case SubscriptNode():
        return _buildScriptSpan(
          context,
          node.children,
          style,
          parentIndex: index,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          isSuperscript: false,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          underlineLinkText: underlineLinkText,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case SuperscriptNode():
        return _buildScriptSpan(
          context,
          node.children,
          style,
          parentIndex: index,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          isSuperscript: true,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          underlineLinkText: underlineLinkText,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case LinkNode():
        return _buildLinkSpan(
          context,
          node,
          style,
          parentIndex: index,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case ImageNode():
        walker.mediaAtom(node.align);
        final AtomKind atomKind = atomKindOf(
          classify(
            node,
            resolveHtml: widget.resolveHtml,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          ),
          node,
        );
        return _buildInlineImageSpan(
          context,
          node,
          style,
          atomKind: atomKind,
          isLink: isLink,
          acc: acc,
        );
      case PictureInlineNode():
        walker.mediaAtom(node.align);
        final AtomKind atomKind = atomKindOf(
          classify(
            node,
            resolveHtml: widget.resolveHtml,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          ),
          node,
        );
        final ImageNode syntheticImage;
        if (widget.resolveHtml) {
          final String chosen = selectPictureSource(node, theme.brightness);
          syntheticImage = ImageNode(
            destination: chosen,
            alt: node.alt,
            title: node.title,
            width: node.width,
            height: node.height,
            widthText: node.widthText,
            heightText: node.heightText,
            align: node.align,
            span: node.span,
          );
        } else {
          final String chosen = theme.brightness == Brightness.dark
              ? (node.darkSource.isNotEmpty
                    ? node.darkSource
                    : node.lightSource)
              : (node.lightSource.isNotEmpty
                    ? node.lightSource
                    : node.darkSource);
          syntheticImage = ImageNode(
            destination: chosen,
            alt: node.alt,
            span: node.span,
          );
        }
        return _buildInlineImageSpan(
          context,
          syntheticImage,
          style,
          atomKind: atomKind,
          isLink: isLink,
          acc: acc,
        );
      case MathInlineNode():
        walker.atom();
        final AtomKind atomKind = atomKindOf(
          classify(
            node,
            resolveHtml: widget.resolveHtml,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          ),
          node,
        );
        final Key? atomKey = atomKind == AtomKind.none
            ? null
            : MarkdownAtomKey(atomKind);
        final MarkdownMathInlineBuilder? builder = delegates.mathInlineBuilder;
        if (builder != null) {
          final InlineSpan custom = builder(
            context,
            node,
            style,
            linkRecognizer,
          );
          if (custom is WidgetSpan) {
            acc.hasWidgetSpan = true;
            final Widget keyedChild =
                atomKey == null || custom.child.key is MarkdownAtomKey
                ? custom.child
                : KeyedSubtree(key: atomKey, child: custom.child);
            final Widget directedChild = _directedAtomChild(keyedChild, acc);
            final WidgetSpan keyedSpan = identical(directedChild, custom.child)
                ? custom
                : WidgetSpan(
                    alignment: custom.alignment,
                    baseline: custom.baseline,
                    style: custom.style,
                    child: directedChild,
                  );
            return _flankVisibleWidgetSpan(keyedSpan, acc);
          }
          acc.recordVisibleAtom(bidiText: node.latex);
          return custom;
        }
        acc.hasWidgetSpan = true;
        if (delegates.enableBuiltInMath) {
          final Widget builtInMath = buildBuiltInInlineMathWidget(
            key: isLink ? null : atomKey,
            context: context,
            node: node,
            style: style,
            theme: theme,
            delegates: delegates,
            urlPolicy: widget.urlPolicy,
            isInsideLink: isLink,
            hasAncestorSelection: acc.env.selectionRegistrar != null,
            textScaler: acc.env.textScaler,
          );
          return _flankVisibleWidgetSpan(
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              style: style,
              child: _directedAtomChild(
                _wrapAtomInLink(
                  builtInMath,
                  isLink: isLink,
                  key: isLink ? atomKey : null,
                ),
                acc,
              ),
            ),
            acc,
          );
        }
        final double baseSize = style.fontSize ?? theme.fontSize;
        final MarkdownChromeMetrics chrome = theme.chromeMetrics;
        final Widget mathChip = Semantics(
          key: isLink ? null : atomKey,
          label: 'Math: ${node.latex}',
          excludeSemantics: true,
          child: Container(
            padding:
                chrome.inlineMathPaddingHorizontal == 4.0 &&
                    chrome.inlineMathPaddingVertical == 1.0
                ? const EdgeInsets.symmetric(horizontal: 4.0, vertical: 1.0)
                : EdgeInsets.symmetric(
                    horizontal: chrome.inlineMathPaddingHorizontal,
                    vertical: chrome.inlineMathPaddingVertical,
                  ),
            decoration: BoxDecoration(
              color: theme.effectiveInlineCodeBackground,
              borderRadius: BorderRadius.circular(
                chrome.inlineMathBorderRadius,
              ),
            ),
            child: MarkdownRichText(
              node.latex,
              style: style.copyWith(
                fontFamily: theme.effectiveCodeFontFamily,
                fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
                fontStyle: FontStyle.italic,
                fontSize: baseSize * chrome.inlineMathFontScale,
                height: 1.2,
              ),
            ),
          ),
        );
        return _flankVisibleWidgetSpan(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _directedAtomChild(
              _wrapAtomInLink(
                mathChip,
                isLink: isLink,
                key: isLink ? atomKey : null,
              ),
              acc,
            ),
          ),
          acc,
        );
      case FootnoteRefNode():
        walker.atom();
        return _buildFootnoteRefSpan(
          node,
          style,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case KbdInlineNode():
        final double baseSize = style.fontSize ?? theme.fontSize;
        final MarkdownChromeMetrics chrome = theme.chromeMetrics;
        final TextStyle kbdStyle = style.copyWith(
          fontFamily: theme.effectiveCodeFontFamily,
          fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
          fontSize: kbdDepth == 0 ? baseSize * chrome.kbdFontScale : baseSize,
          height: chrome.kbdLineHeight,
          color: linkRecognizer != null
              ? style.color
              : theme.effectiveCodeForeground,
        );
        if (kbdDepth >= maxVisualKbdDepth) {
          return TextSpan(
            style: kbdStyle,
            children: _buildInlines(
              context,
              node.children,
              kbdStyle,
              parentIndex: index,
              inlineHtmlDepth: inlineHtmlDepth,
              kbdDepth: kbdDepth + 1,
              linkRecognizer: linkRecognizer,
              isLink: isLink,
              underlineLinkText: underlineLinkText,
              recognizerPool: recognizerPool,
              nextRecognizers: nextRecognizers,
              acc: acc,
            ),
          );
        }
        acc.hasWidgetSpan = true;
        final _InlineBuildAccumulator childAcc = _InlineBuildAccumulator(
          acc.env,
          walker,
          scopeRoot: acc.scopeRoot,
          resolveHtml: acc.resolveHtml,
          atomDirection: acc.embedding,
        );
        final int recognizersBefore = nextRecognizers.length;
        final List<InlineSpan> kbdChildren = childAcc.closeAllDirectionScopes(
          _buildInlines(
            context,
            node.children,
            kbdStyle,
            parentIndex: index,
            ownContext: true,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth + 1,
            linkRecognizer: null,
            isLink: false,
            recognizerPool: recognizerPool,
            nextRecognizers: nextRecognizers,
            acc: childAcc,
          ),
        );
        childAcc.finish();
        acc.recordAtomContent(childAcc);
        final AtomKind atomKind = atomKindOf(
          classify(
            node,
            resolveHtml: widget.resolveHtml,
            inlineHtmlDepth: inlineHtmlDepth,
            kbdDepth: kbdDepth,
          ),
          node,
        );
        final Key? atomKey = atomKind == AtomKind.none
            ? null
            : MarkdownAtomKey(atomKind);
        final TextSpan kbdSpan = TextSpan(
          style: kbdStyle,
          children: kbdChildren,
        );
        final InlineRunTables kbdTables = childAcc.tables.resolve(
          kbdSpan,
          holdsPlaceholders: childAcc.hasWidgetSpan,
        );
        final Widget keycap = Semantics(
          key: isLink ? null : atomKey,
          label: 'Key ${node.toPlainText()}',
          excludeSemantics: true,
          child: Container(
            padding:
                chrome.kbdPaddingHorizontal == 5.0 &&
                    chrome.kbdPaddingVertical == 1.5
                ? const EdgeInsets.symmetric(horizontal: 5.0, vertical: 1.5)
                : EdgeInsets.symmetric(
                    horizontal: chrome.kbdPaddingHorizontal,
                    vertical: chrome.kbdPaddingVertical,
                  ),
            decoration: BoxDecoration(
              color: theme.codeBackground,
              borderRadius: BorderRadius.circular(chrome.kbdBorderRadius),
              border: Border(
                top: themeBorderSide(theme.border, chrome.kbdBorderWidth),
                left: themeBorderSide(theme.border, chrome.kbdBorderWidth),
                right: themeBorderSide(theme.border, chrome.kbdBorderWidth),
                bottom: themeBorderSide(
                  theme.border,
                  chrome.kbdBottomBorderWidth,
                ),
              ),
            ),
            child: inlineRunLeafOf(
              kbdSpan,
              kbdTables,
              hasWidgetSpan: childAcc.hasWidgetSpan,
              hasRecognizers: nextRecognizers.length != recognizersBefore,
              flowText: false,
              theme: theme,
              controller: widget.controller,
              resolveHtml: widget.resolveHtml,
              env: null,
            ),
          ),
        );
        return _flankVisibleWidgetSpan(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _directedAtomChild(
              _wrapAtomInLink(
                keycap,
                isLink: isLink,
                key: isLink ? atomKey : null,
              ),
              acc,
            ),
          ),
          acc,
        );
      case AbbrInlineNode():
        return _buildAbbrSpan(
          context,
          node.children,
          style,
          node: node,
          title: node.title,
          parentIndex: index,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case AnchorInlineNode():
        final List<String> slugs = anchorInlineNodeSlugs(node);
        final List<InlineSpan> anchorChildren = node.children.isEmpty
            ? const <InlineSpan>[]
            : _buildInlines(
                context,
                node.children,
                style,
                parentIndex: index,
                inlineHtmlDepth: inlineHtmlDepth,
                kbdDepth: kbdDepth,
                linkRecognizer: linkRecognizer,
                isLink: isLink,
                underlineLinkText: underlineLinkText,
                recognizerPool: recognizerPool,
                nextRecognizers: nextRecognizers,
                acc: acc,
              );
        if (widget.controller != null && slugs.isNotEmpty) {
          // Non-const instance so identity-keyed control resolution keeps each
          // anchor distinct even when childless.
          // ignore: prefer_const_constructors
          final TextSpan anchorSpan = TextSpan(
            style: node.children.isEmpty ? null : style,
            children: anchorChildren,
          );
          acc.tables.recordControl(
            anchorSpan,
            kind: InlineControlKind.anchor,
            key: slugs.first,
            anchorSlugs: slugs,
          );
          return anchorSpan;
        }
        if (anchorChildren.isEmpty) {
          return const TextSpan();
        }
        return TextSpan(style: style, children: anchorChildren);
      case RawHtmlInlineNode():
        return const TextSpan();
    }
  }

  InlineSpan _buildScriptSpan(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    TextStyle style, {
    int start = 0,
    int? end,
    required int? parentIndex,
    required int inlineHtmlDepth,
    int kbdDepth = 0,
    required bool isSuperscript,
    required TapGestureRecognizer? linkRecognizer,
    required bool isLink,
    bool underlineLinkText = false,
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    if (inlineHtmlDepth >= maxInlineHtmlWidgetDepth) {
      return TextSpan(
        style: style,
        children: _buildInlines(
          context,
          nodes,
          style,
          start: start,
          end: end,
          parentIndex: parentIndex,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          underlineLinkText: underlineLinkText,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        ),
      );
    }
    final double baseSize = style.fontSize ?? widget.theme.fontSize;
    final MarkdownChromeMetrics chrome = widget.theme.chromeMetrics;
    final TextStyle scriptStyle = style.copyWith(
      fontSize: baseSize * chrome.scriptFontScale,
    );
    final bool hadFloatedMedia = acc.hasFloatedMedia;
    final ({List<InlineSpan> spans, bool drewContent}) built =
        _buildInlineFrame(
          context,
          nodes,
          scriptStyle,
          start: start,
          end: end,
          parentIndex: parentIndex,
          inlineHtmlDepth: inlineHtmlDepth + 1,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          underlineLinkText: underlineLinkText,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
    if (!built.drewContent && acc.hasFloatedMedia == hadFloatedMedia) {
      return built.spans.isEmpty
          ? const TextSpan()
          : TextSpan(style: scriptStyle, children: built.spans);
    }
    final TextSpan span = TextSpan(style: scriptStyle, children: built.spans);
    acc.tables.recordShift(
      span,
      factor: isSuperscript
          ? -chrome.superscriptOffsetFactor
          : chrome.subscriptOffsetFactor,
      baseFontSize: baseSize,
    );
    return span;
  }

  /// An abbreviation (`AbbrInlineNode`, or a raw `<abbr title>` pair).
  ///
  /// Without an `abbrBuilder` it is text in the paragraph's run: its children
  /// are built in the run under a dotted underline, and below
  /// [maxInlineHtmlWidgetDepth] a titled abbreviation that draws records one
  /// [InlineControlKind.abbr] control carrying its title, whose tooltip and
  /// semantics `InlineControlScope` and `assembleInlineSemantics` provide. The
  /// span carries no recognizer of its own, so inside a live link its text
  /// keeps the link's recognizer and cursor.
  ///
  /// With an `abbrBuilder` the builder's widget is one atomic placeholder
  /// standing for the abbreviation's text.
  InlineSpan _buildAbbrSpan(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    TextStyle style, {
    AbbrInlineNode? node,
    required String title,
    int start = 0,
    int? end,
    required int? parentIndex,
    required int inlineHtmlDepth,
    int kbdDepth = 0,
    required TapGestureRecognizer? linkRecognizer,
    required bool isLink,
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    final MarkdownThemeData theme = widget.theme;
    final int limit = end ?? nodes.length;
    final TextStyle abbrStyle = style.copyWith(
      decoration: _combineDecoration(
        style.decoration,
        TextDecoration.underline,
      ),
      decorationStyle: TextDecorationStyle.dotted,
      decorationColor: theme.muted,
    );
    final bool belowDepthBound = inlineHtmlDepth < maxInlineHtmlWidgetDepth;
    final MarkdownAbbrBuilder? builder = widget.delegates.abbrBuilder;
    if (builder == null || !belowDepthBound) {
      final bool hadFloatedMedia = acc.hasFloatedMedia;
      final ({List<InlineSpan> spans, bool drewContent}) built =
          _buildInlineFrame(
            context,
            nodes,
            abbrStyle,
            start: start,
            end: limit,
            parentIndex: parentIndex,
            inlineHtmlDepth: belowDepthBound
                ? inlineHtmlDepth + 1
                : inlineHtmlDepth,
            kbdDepth: kbdDepth,
            linkRecognizer: linkRecognizer,
            isLink: isLink,
            recognizerPool: recognizerPool,
            nextRecognizers: nextRecognizers,
            acc: acc,
          );
      if (built.spans.isEmpty) {
        return const TextSpan();
      }
      final TextSpan span = TextSpan(style: abbrStyle, children: built.spans);
      if (belowDepthBound &&
          title.isNotEmpty &&
          (built.drewContent || acc.hasFloatedMedia != hadFloatedMedia)) {
        acc.tables.recordControl(
          span,
          kind: InlineControlKind.abbr,
          key: title,
          tooltip: title,
        );
      }
      return span;
    }
    final _InlineBuildAccumulator childAcc = _InlineBuildAccumulator(
      acc.env,
      acc.walker,
      scopeRoot: acc.scopeRoot,
      resolveHtml: acc.resolveHtml,
      atomDirection: acc.embedding,
    );
    final int recognizersBefore = nextRecognizers.length;
    final ({List<InlineSpan> spans, bool drewContent}) built =
        _buildInlineFrame(
          context,
          nodes,
          abbrStyle,
          start: start,
          end: limit,
          parentIndex: parentIndex,
          inlineHtmlDepth: inlineHtmlDepth + 1,
          kbdDepth: kbdDepth,
          linkRecognizer: null,
          isLink: false,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: childAcc,
        );
    final List<InlineSpan> labelSpans = childAcc.closeAllDirectionScopes(
      built.spans,
    );
    if (!built.drewContent && !childAcc.hasFloatedMedia) {
      if (childAcc.hasWidgetSpan || childAcc.tables.hasPendingControls) {
        if (childAcc.hasWidgetSpan) {
          acc.hasWidgetSpan = true;
        }
        acc.tables.adoptPendingControls(childAcc.tables);
        return TextSpan(children: labelSpans);
      }
      return const TextSpan();
    }
    acc.hasWidgetSpan = true;
    if (childAcc.hasFloatedMedia) {
      acc.hasFloatedMedia = true;
    }
    childAcc.finish();
    acc.recordAtomContent(childAcc);
    final TextSpan labelSpan = TextSpan(style: abbrStyle, children: labelSpans);
    final InlineRunTables labelTables = childAcc.tables.resolve(
      labelSpan,
      holdsPlaceholders: childAcc.hasWidgetSpan,
    );
    final Widget labelWidget = inlineRunLeafOf(
      labelSpan,
      labelTables,
      hasWidgetSpan: childAcc.hasWidgetSpan,
      hasRecognizers: nextRecognizers.length != recognizersBefore,
      flowText: false,
      theme: theme,
      controller: widget.controller,
      resolveHtml: widget.resolveHtml,
      env: null,
    );
    final Widget builtWidget = builder(
      context,
      node ??
          AbbrInlineNode(
            title: title,
            children: nodes.sublist(start, limit),
            span: nodes[start - 1].span,
          ),
      labelWidget,
    );
    final Widget semanticAbbr = Semantics(
      container: true,
      label: _inlinesSliceToPlainText(nodes, start, limit),
      tooltip: title,
      excludeSemantics: true,
      child: builtWidget,
    );
    return _flankVisibleWidgetSpan(
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: _directedAtomChild(
          _wrapAtomInLink(semanticAbbr, isLink: isLink),
          acc,
        ),
      ),
      acc,
    );
  }

  /// Records [span], a link's built span, as a titled range of the run: a
  /// node with [title] as its tooltip, and the tooltip under a hover or a
  /// touch long press, as a browser shows the `title` of a link that has no
  /// action of its own.
  void _recordTitledRange(
    TextSpan span,
    String title,
    _InlineBuildAccumulator acc,
  ) {
    acc.tables.recordControl(
      span,
      kind: InlineControlKind.abbr,
      key: title,
      tooltip: title,
    );
  }

  /// The live link whose children are being built, or `null` outside one.
  ///
  /// It is the one carrier of the link for everything built inside it: the
  /// widgets that wrap themselves in the link read its action and address,
  /// and an image reads it at any depth.
  _EnclosingLink? _enclosingLink;

  InlineSpan _buildLinkSpan(
    BuildContext context,
    LinkNode node,
    TextStyle style, {
    required int parentIndex,
    int inlineHtmlDepth = 0,
    int kbdDepth = 0,
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    final String destination = node.destination.trim();
    final MarkdownUrlPolicy policy = widget.urlPolicy;
    final bool isAllowed = isMarkdownLinkAllowed(
      destination,
      policy,
      widget.delegates.linkFilter,
    );

    InlineSpan? anchorSpan;
    if (widget.controller != null) {
      final List<String> anchorSlugs = linkNodeAnchorSlugs(
        node,
        resolveHtml: widget.resolveHtml,
      );
      if (anchorSlugs.isNotEmpty) {
        // Non-const marker so identity-keyed control resolution places each
        // prefix link anchor at its exact UTF-16 offset.
        // ignore: prefer_const_constructors
        final TextSpan marker = TextSpan(children: const <InlineSpan>[]);
        acc.tables.recordControl(
          marker,
          kind: InlineControlKind.anchor,
          key: anchorSlugs.first,
          anchorSlugs: anchorSlugs,
        );
        anchorSpan = marker;
      }
    }

    if (!isAllowed) {
      final List<InlineSpan> blockedChildren = _buildInlines(
        context,
        node.children,
        style,
        parentIndex: parentIndex,
        inlineHtmlDepth: inlineHtmlDepth,
        kbdDepth: kbdDepth,
        linkRecognizer: null,
        isLink: false,
        recognizerPool: recognizerPool,
        nextRecognizers: nextRecognizers,
        acc: acc,
      );
      final TextSpan blockedSpan = TextSpan(
        style: style,
        children: anchorSpan == null
            ? blockedChildren
            : <InlineSpan>[anchorSpan, ...blockedChildren],
      );
      final String? title = node.title;
      if (title != null &&
          title.isNotEmpty &&
          _drawnLinkContentOf(blockedChildren) != _DrawnLinkContent.nothing) {
        _recordTitledRange(blockedSpan, title, acc);
      }
      return blockedSpan;
    }

    final bool isFragment = destination.startsWith('#');
    final Uri? parsedUri = Uri.tryParse(destination);
    final bool isWeb = markdownWebUri(destination) != null;

    final MarkdownBuilderDelegates delegates = widget.delegates;
    final MarkdownController? controller = widget.controller;
    final bool hasAction =
        delegates.onTapLink != null ||
        (isWeb && delegates.onOpenWebLink != null) ||
        (isFragment && controller != null && delegates.autoScrollToAnchors);

    VoidCallback? onTap;
    TapGestureRecognizer? recognizer;
    final String linkKey = '$destination\u0000${node.title ?? ''}';

    if (hasAction) {
      onTap = () {
        if (!isMarkdownLinkAllowed(destination, policy, delegates.linkFilter)) {
          return;
        }
        if (isFragment && controller != null && delegates.autoScrollToAnchors) {
          unawaited(
            controller.scrollToAnchor(
              destination.substring(1),
              revealCollapsed: true,
            ),
          );
        }
        delegates.onTapLink?.call(destination, node.title);
        if (isWeb && delegates.onOpenWebLink != null) {
          final Uri? webUri = markdownWebUri(destination);
          if (webUri != null) {
            delegates.onOpenWebLink!(webUri);
          }
        }
      };
      recognizer = _acquireRecognizer(
        linkKey,
        onTap,
        recognizerPool,
        nextRecognizers,
        announced: !widget.insideBlockLinkTarget,
      );
    }

    final Color linkColor = widget.theme.effectiveLinkColor;
    final bool hasVisualMedia = _containsVisualMediaInline(
      node.children,
      resolveHtml: widget.resolveHtml,
    );
    final TextStyle linkStyle = hasVisualMedia
        ? style.copyWith(color: linkColor)
        : _applyLinkUnderline(style.copyWith(color: linkColor), true);

    final _EnclosingLink? outerLink = _enclosingLink;
    final _EnclosingLink link = _EnclosingLink(
      node: node,
      destination: destination,
      url: parsedUri,
      onTap: onTap,
      insideBlockLinkTarget: widget.insideBlockLinkTarget,
    );
    _enclosingLink = link;
    final List<InlineSpan> linkChildren;
    try {
      linkChildren = _buildInlines(
        context,
        node.children,
        linkStyle,
        parentIndex: parentIndex,
        inlineHtmlDepth: inlineHtmlDepth,
        kbdDepth: kbdDepth,
        linkRecognizer: recognizer,
        isLink: true,
        underlineLinkText: hasVisualMedia,
        recognizerPool: recognizerPool,
        nextRecognizers: nextRecognizers,
        acc: acc,
      );
    } finally {
      _enclosingLink = outerLink;
    }
    final TextSpan linkSpan = TextSpan(
      style: linkStyle,
      children: anchorSpan == null
          ? linkChildren
          : <InlineSpan>[anchorSpan, ...linkChildren],
    );
    // One focus owner per link. Inside a block link target the target is
    // the stop; elsewhere a live link whose content is exactly one inline
    // widget keeps that widget's own link focus; one that draws nothing has
    // no stop; every other live link is one control of the text run, read
    // from the built spans before the paragraph's flank marks exist.
    final _DrawnLinkContent drawn = _drawnLinkContentOf(linkChildren);
    link.inTextRun =
        !link.insideBlockLinkTarget &&
        onTap != null &&
        drawn == _DrawnLinkContent.more;
    final String? title = node.title;
    link.titleInRun =
        title != null &&
        title.isNotEmpty &&
        (link.inTextRun ||
            (drawn != _DrawnLinkContent.nothing &&
                (link.insideBlockLinkTarget ||
                    drawn == _DrawnLinkContent.more)));
    if (link.inTextRun) {
      acc.tables.recordControl(
        linkSpan,
        kind: InlineControlKind.link,
        key: linkKey,
        onActivate: onTap,
        tooltip: link.titleInRun ? title : null,
      );
    } else if (link.titleInRun) {
      _recordTitledRange(linkSpan, title!, acc);
    }
    return linkSpan;
  }

  /// Appends [blocks] to [spans], the run's spans, each as one atomic inline
  /// block on the baseline of its last line, with one separating space
  /// before each block that follows the run's text ([afterText]) or another
  /// block, and one after the last block when the back-links follow it
  /// ([beforeBackLinks]).
  ///
  /// Each space is written through [InlineRunTablesBuilder.insertUnit] in
  /// [style], the run's style, so the run's tables record it as an inserted
  /// unit.
  void _appendInlineBlocks(
    List<InlineSpan> spans,
    List<Widget> blocks,
    TextStyle style, {
    required bool afterText,
    required bool beforeBackLinks,
    required _InlineBuildAccumulator acc,
  }) {
    final MarkdownThemeData theme = widget.theme;
    final double topMargin =
        _footnoteInlineListTopMargin *
        theme.listMetrics.scaleFactorFor(theme.fontSize);
    for (int i = 0; i < blocks.length; i++) {
      if (i > 0 || afterText) {
        spans.add(acc.tables.insertUnit(0x20, style: style));
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: _InlineBlockBox(topMargin: topMargin, child: blocks[i]),
        ),
      );
    }
    if (beforeBackLinks) {
      spans.add(acc.tables.insertUnit(0x20, style: style));
    }
    acc.hasWidgetSpan = true;
  }

  /// The back-link run of a footnote definition, drawn after its last
  /// paragraph's text or as a line of its own: `' '` when [run] leads with a
  /// space, then per occurrence an arrow, its raised occurrence number from
  /// the second on, and a `' '` before each later occurrence.
  ///
  /// Every span is plain text, so the run's text is the rendered text's
  /// back-link string, breaks and collapses as text, and is found and
  /// selected as text. Each occurrence records one [InlineControlKind.backLink]
  /// control over its arrow and number, and each number one shifted run.
  /// [bodyStyle] is the note's resolved body style; the spaces take it from
  /// the paragraph root.
  List<InlineSpan> _footnoteBackLinkSpans(
    FootnoteBackLinkRun run,
    TextStyle bodyStyle, {
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final double noteSize = bodyStyle.fontSize ?? theme.fontSize;
    final TextStyle arrowStyle = bodyStyle.copyWith(
      color: theme.effectiveLinkColor,
      fontSize: noteSize,
      fontFamily: theme.effectiveCodeFontFamily,
      fontFamilyFallback: withSymbolFallback(
        MarkdownThemeData.defaultCodeFontFallback,
      ),
      decoration: TextDecoration.none,
    );
    final TextStyle numberStyle = bodyStyle.copyWith(
      color: theme.effectiveLinkColor,
      fontSize: noteSize * chrome.scriptFontScale,
      decoration: TextDecoration.none,
    );
    final List<InlineSpan> spans = <InlineSpan>[
      if (run.leadingSpace) const TextSpan(text: ' '),
    ];
    for (int occurrence = 1; occurrence <= run.count; occurrence++) {
      if (occurrence > 1) {
        spans.add(const TextSpan(text: ' '));
      }
      void activate() => run.onNavigate(occurrence);
      final TapGestureRecognizer recognizer = _acquireRecognizer(
        'backref:${run.label}:$occurrence',
        activate,
        recognizerPool,
        nextRecognizers,
      );
      final TextSpan arrow = TextSpan(
        text: '↩',
        style: arrowStyle,
        recognizer: recognizer,
        mouseCursor: SystemMouseCursors.click,
      );
      final TextSpan? number = occurrence > 1
          ? TextSpan(
              text: '$occurrence',
              style: numberStyle,
              recognizer: recognizer,
              mouseCursor: SystemMouseCursors.click,
            )
          : null;
      if (number != null) {
        acc.tables.recordShift(
          number,
          factor: -chrome.superscriptOffsetFactor,
          baseFontSize: noteSize,
        );
      }
      final TextSpan link = TextSpan(children: <InlineSpan>[arrow, ?number]);
      acc.tables.recordControl(
        link,
        kind: InlineControlKind.backLink,
        key: '${run.label}:$occurrence',
        onActivate: activate,
        semanticsLabel: occurrence == 1
            ? 'Back to footnote reference ${run.index}'
            : 'Back to footnote reference ${run.index}-$occurrence',
      );
      spans.add(link);
    }
    return spans;
  }

  TextSpan _buildFootnoteRefSpan(
    FootnoteRefNode node,
    TextStyle style, {
    required Map<String, List<TapGestureRecognizer>>? recognizerPool,
    required List<_TrackedRecognizer> nextRecognizers,
    required _InlineBuildAccumulator acc,
  }) {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final double baseSize = style.fontSize ?? theme.fontSize;
    final String labelText = '[${node.index}]';
    final String suffix = node.occurrenceIndex > 1
        ? '-${node.occurrenceIndex}'
        : '';
    final String refAnchorId = 'fnref-${node.label}$suffix';
    final String targetAnchorId = 'fn-${node.label}';

    void handleTap() {
      final MarkdownController? ctrl = widget.controller;
      if (ctrl != null) {
        unawaited(ctrl.scrollToAnchor(targetAnchorId, revealCollapsed: true));
      } else {
        widget.delegates.onTapLink?.call('#$targetAnchorId', null);
      }
    }

    final TapGestureRecognizer recognizer = _acquireRecognizer(
      'fnref:$refAnchorId',
      handleTap,
      recognizerPool,
      nextRecognizers,
    );
    acc.recordText(labelText);
    final TextSpan span = TextSpan(
      text: labelText,
      style: style.copyWith(
        color: theme.effectiveLinkColor,
        fontSize: baseSize * chrome.footnoteRefFontScale,
        fontWeight: footnoteRefFontWeight,
        decoration: TextDecoration.none,
      ),
      recognizer: recognizer,
      mouseCursor: SystemMouseCursors.click,
    );
    acc.tables.recordShift(
      span,
      factor: -chrome.footnoteRefOffsetFactor,
      baseFontSize: baseSize,
    );
    acc.tables.recordControl(
      span,
      kind: InlineControlKind.footnoteRef,
      key: refAnchorId,
      onActivate: handleTap,
      semanticsLabel: 'Footnote ${node.index}',
      anchorSlugs: <String>[refAnchorId],
    );
    return span;
  }

  /// Wraps [atom], an inline widget with no control of its own, in the
  /// enclosing link when it is the outermost widget of a live link: part of
  /// the link's node, or of the link's text-run control when the text run
  /// holds the link ([_LinkNodeMode.inRunLink]).
  Widget _wrapAtomInLink(Widget atom, {required bool isLink, Key? key}) {
    if (!isLink) {
      return atom;
    }
    assert(_enclosingLink != null);
    final _EnclosingLink link = _enclosingLink!;
    return _InlineLink(
      key: key,
      link: link,
      theme: widget.theme,
      content: (BuildContext _, FocusNode? Function() _) => (
        child: atom,
        mode: link.focusHeldOutside
            ? _LinkNodeMode.inRunLink
            : _LinkNodeMode.merged,
      ),
    );
  }

  InlineSpan _buildInlineImageSpan(
    BuildContext context,
    ImageNode node,
    TextStyle style, {
    required AtomKind atomKind,
    required bool isLink,
    required _InlineBuildAccumulator acc,
  }) {
    acc.hasWidgetSpan = true;
    final MarkdownFloatSide? floatSide = widget.resolveHtml
        ? floatSideOf(node.align)
        : null;
    if (floatSide != null) {
      acc.hasFloatedMedia = true;
    }
    final Key? atomKey = atomKind == AtomKind.none
        ? null
        : MarkdownAtomKey(atomKind);
    final InlineMediaVAlign vAlign = inlineMediaVAlignOf(
      node.align,
      resolveHtml: widget.resolveHtml,
    );
    Widget child = _buildInlineImage(
      context,
      node,
      style,
      isLink: isLink,
      floatSide: floatSide,
      key: vAlign == InlineMediaVAlign.baseline ? atomKey : null,
    );
    if (vAlign != InlineMediaVAlign.baseline) {
      final TextStyle metricsStyle = style.fontSize != null
          ? style
          : style.copyWith(fontSize: widget.theme.fontSize);
      child = _InlineMediaBaselineBox(
        key: atomKey,
        vAlign: vAlign,
        textStyle: metricsStyle,
        textScaler: acc.env.textScaler,
        child: child,
      );
    }
    final WidgetSpan span = floatSide != null
        ? FloatSpan(
            side: floatSide,
            style: const TextStyle(decoration: TextDecoration.none),
            child: _directedAtomChild(child, acc),
          )
        : WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            style: const TextStyle(decoration: TextDecoration.none),
            child: _directedAtomChild(child, acc),
          );
    if (isLink &&
        _enclosingLink!.onTap != null &&
        _holdsBackLinkedImage(
          context,
          node,
          _enclosingLink!,
          delegates: widget.delegates,
          urlPolicy: widget.urlPolicy,
          remoteImagesApproved: widget.remoteImagesApproved,
          textStyle: style,
        )) {
      acc.tables.recordHeldBackCard(span);
    }
    // A floated image is out of the line: no bidi flank goes around it.
    return floatSide != null ? span : _flankVisibleWidgetSpan(span, acc);
  }

  /// Builds the inline image [node]: wrapped in the enclosing link when it is
  /// directly inside a live link, or styled for the enclosing link when nested
  /// inside an atomic linked widget (such as `<kbd>` or `<abbr>`).
  Widget _buildInlineImage(
    BuildContext context,
    ImageNode node,
    TextStyle style, {
    required bool isLink,
    MarkdownFloatSide? floatSide,
    Key? key,
  }) {
    final _EnclosingLink? link = _enclosingLink;
    if (isLink) {
      assert(link != null);
      return _buildLinkedImageWidget(
        key: key,
        node: node,
        link: link!,
        floatSide: floatSide,
        theme: widget.theme,
        delegates: widget.delegates,
        urlPolicy: widget.urlPolicy,
        remoteImagesApproved: widget.remoteImagesApproved,
        onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
        textStyle: style,
      );
    }
    if (link == null) {
      return buildMarkdownImageWidget(
        key: key,
        context: context,
        node: node,
        theme: widget.theme,
        delegates: widget.delegates,
        urlPolicy: widget.urlPolicy,
        remoteImagesApproved: widget.remoteImagesApproved,
        onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
        textStyle: style,
      );
    }
    final _LinkedImage image = _requestLinkedImage(
      context,
      node,
      link,
      delegates: widget.delegates,
      urlPolicy: widget.urlPolicy,
      remoteImagesApproved: widget.remoteImagesApproved,
      textStyle: style,
    );
    return _withImageTitle(
      (Key? key) => _drawLinkedImage(
        key: key,
        context: context,
        node: node,
        link: link,
        image: image,
        theme: widget.theme,
        delegates: widget.delegates,
        onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
      ),
      node,
      widget.theme,
      key: key,
    );
  }
}

/// Maps an HTML `<img>` `align` attribute value to its inline vertical
/// alignment when [resolveHtml] is `true` and the value does not float.
///
/// Matches the eleven HTML `img` `align` keywords without regard to ASCII case
/// through [htmlImgAlignOf] and [floatSideOf]. The float keywords (`left`,
/// `right`) give [InlineMediaVAlign.baseline]: the flow places the float, and
/// only a float past the cap of one flow is drawn inline, on the baseline.
InlineMediaVAlign inlineMediaVAlignOf(
  String? rawAlign, {
  required bool resolveHtml,
}) {
  if (!resolveHtml || floatSideOf(rawAlign) != null) {
    return InlineMediaVAlign.baseline;
  }
  return switch (htmlImgAlignOf(rawAlign)) {
    'texttop' => InlineMediaVAlign.textTop,
    'top' => InlineMediaVAlign.lineTop,
    'absbottom' => InlineMediaVAlign.lineBottom,
    'middle' || 'center' => InlineMediaVAlign.midOnBaseline,
    'absmiddle' || 'abscenter' => InlineMediaVAlign.cssMiddle,
    _ => InlineMediaVAlign.baseline,
  };
}

final class _InlineMediaBaselineBox extends SingleChildRenderObjectWidget {
  const _InlineMediaBaselineBox({
    super.key,
    required this.vAlign,
    required this.textStyle,
    required this.textScaler,
    required Widget super.child,
  });

  final InlineMediaVAlign vAlign;
  final TextStyle textStyle;
  final TextScaler textScaler;

  @override
  RenderInlineMediaBaselineBox createRenderObject(BuildContext context) =>
      RenderInlineMediaBaselineBox(
        vAlign: vAlign,
        textStyle: textStyle,
        textScaler: textScaler,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderInlineMediaBaselineBox renderObject,
  ) {
    renderObject
      ..vAlign = vAlign
      ..textStyle = textStyle
      ..textScaler = textScaler;
  }
}

/// Builds a security-gated image widget respecting [MarkdownUrlPolicy],
/// [MarkdownImagePolicy], and optional [MarkdownBuilderDelegates.imageBuilder],
/// for an image outside any live link.
Widget buildMarkdownImageWidget({
  Key? key,
  required BuildContext context,
  required ImageNode node,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  VoidCallback? onRequestLoadRemoteImages,
  TextStyle? textStyle,
}) {
  final (
    :String destination,
    :bool isRemote,
    :MarkdownImageRefusal? refusal,
  ) = _resolveImage(
    node,
    delegates: delegates,
    urlPolicy: urlPolicy,
    remoteImagesApproved: remoteImagesApproved,
  );
  final MarkdownImageRequestBuilder? requestBuilder =
      delegates.imageRequestBuilder;
  if (requestBuilder == null) {
    return _withImageTitle(
      (Key? key) => _drawImage(
        key: key,
        context: context,
        node: node,
        theme: theme,
        delegates: delegates,
        destination: destination,
        isRemote: isRemote,
        refusal: refusal,
        onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      ),
      node,
      theme,
      key: key,
    );
  }
  final MarkdownImageRequest request = MarkdownImageRequest(
    node: node,
    destination: destination,
    linkDestination: null,
    refusal: refusal,
    textStyle: textStyle,
  );
  return _withImageTitle(
    (Key? key) => Builder(
      key: key,
      builder: (BuildContext scopedContext) =>
          requestBuilder(scopedContext, request) ??
          _drawImage(
            context: scopedContext,
            node: node,
            theme: theme,
            delegates: delegates,
            destination: destination,
            isRemote: isRemote,
            refusal: refusal,
            onRequestLoadRemoteImages: onRequestLoadRemoteImages,
          ),
    ),
    node,
    theme,
    key: key,
  );
}

/// An image inside a live link, judged once: its destination, whether it is
/// remote, why the engine would not draw it, and the widget the request
/// builder returned for it (`null` with no builder, or when it declined).
typedef _LinkedImage = ({
  String destination,
  bool isRemote,
  MarkdownImageRefusal? refusal,
  Widget? custom,
});

/// Judges [node] inside [link] and calls the request builder once, in
/// [context], with the link's destination on the request.
_LinkedImage _requestLinkedImage(
  BuildContext context,
  ImageNode node,
  _EnclosingLink link, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  TextStyle? textStyle,
}) {
  final (
    :String destination,
    :bool isRemote,
    :MarkdownImageRefusal? refusal,
  ) = _resolveImage(
    node,
    delegates: delegates,
    urlPolicy: urlPolicy,
    remoteImagesApproved: remoteImagesApproved,
  );
  return (
    destination: destination,
    isRemote: isRemote,
    refusal: refusal,
    custom: delegates.imageRequestBuilder?.call(
      context,
      MarkdownImageRequest(
        node: node,
        destination: destination,
        linkDestination: link.destination,
        refusal: refusal,
        textStyle: textStyle,
      ),
    ),
  );
}

/// Whether the engine draws its held-back card, with its Load remote images
/// button, for a linked [image]: the image waits for approval and no request
/// builder replaced the card.
///
/// When this holds for a linked image, the held-back card stands beside the
/// link's semantics node ([_LinkNodeMode.siblings]) so its Load button keeps a
/// node of its own.
bool _drawsHeldBackCard(_LinkedImage image) =>
    image.custom == null &&
    image.refusal == MarkdownImageRefusal.remoteNeedsApproval;

/// Whether the widget build of the linked image [node], the outermost widget
/// of [link], draws the engine's held-back card: the reading of
/// [_requestLinkedImage] and [_drawsHeldBackCard] that
/// [_buildLinkedImageWidget] makes, taken at span build so the text run
/// splits the link around the card.
///
/// The request builder is called only for an image that waits for approval,
/// the one case in which its answer decides.
bool _holdsBackLinkedImage(
  BuildContext context,
  ImageNode node,
  _EnclosingLink link, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  TextStyle? textStyle,
}) {
  final MarkdownImageRefusal? refusal = _resolveImage(
    node,
    delegates: delegates,
    urlPolicy: urlPolicy,
    remoteImagesApproved: remoteImagesApproved,
  ).refusal;
  return refusal == MarkdownImageRefusal.remoteNeedsApproval &&
      _drawsHeldBackCard(
        _requestLinkedImage(
          context,
          node,
          link,
          delegates: delegates,
          urlPolicy: urlPolicy,
          remoteImagesApproved: remoteImagesApproved,
          textStyle: textStyle,
        ),
      );
}

/// What the built content of a link draws, for the link's one focus owner.
enum _DrawnLinkContent {
  /// No text and no inline widget.
  nothing,

  /// Exactly one inline widget and no text.
  oneWidget,

  /// Any text, or two or more inline widgets.
  more,
}

/// Reads what [spans], a link's built content, draws: its text code units
/// and its placeholders, at any depth. A deferred flank holds its atom with
/// no mark yet, so it counts as that one placeholder. The walk stops at the
/// first code unit or the second placeholder.
_DrawnLinkContent _drawnLinkContentOf(List<InlineSpan> spans) {
  int placeholders = 0;
  bool visit(InlineSpan span) {
    if (span is PlaceholderSpan) {
      placeholders++;
      return placeholders < 2;
    }
    if (span is TextSpan) {
      final String? text = span.text;
      if (text != null && text.isNotEmpty) {
        return false;
      }
      final List<InlineSpan>? children = span.children;
      if (children != null) {
        for (final InlineSpan child in children) {
          if (!visit(child)) {
            return false;
          }
        }
      }
    }
    return true;
  }

  for (final InlineSpan span in spans) {
    if (!visit(span)) {
      return _DrawnLinkContent.more;
    }
  }
  return placeholders == 0
      ? _DrawnLinkContent.nothing
      : _DrawnLinkContent.oneWidget;
}

/// The widget for a linked [image]: the request builder's, else the
/// engine's own drawing inside [link].
Widget _drawLinkedImage({
  Key? key,
  required BuildContext context,
  required ImageNode node,
  required _EnclosingLink link,
  required _LinkedImage image,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  VoidCallback? onRequestLoadRemoteImages,
  _SiblingLink? siblingLink,
}) {
  final Widget? custom = image.custom;
  if (custom != null) {
    return key == null || custom.key is MarkdownAtomKey
        ? custom
        : KeyedSubtree(key: key, child: custom);
  }
  return _drawImage(
    key: key,
    context: context,
    node: node,
    theme: theme,
    delegates: delegates,
    destination: image.destination,
    isRemote: image.isRemote,
    refusal: image.refusal,
    onRequestLoadRemoteImages: onRequestLoadRemoteImages,
    link: link,
    siblingLink: siblingLink,
  );
}

/// Builds the inline image [node] as the outermost widget of the live [link]:
/// one [_InlineLink] whose content is the image.
///
/// The engine's held-back card stands beside the link's node
/// ([_LinkNodeMode.siblings]), so its Load button keeps a node of its own,
/// and keeps its focus node inside a link the text run holds, as the card's
/// own stop between the link's pieces; everything else, a builder's widget
/// included, is part of the link's node, or of the link's text-run control
/// ([_LinkNodeMode.inRunLink]). Inside a block link target the card too is
/// part of the target's link node, with no focus of its own; its Load button
/// keeps its own.
Widget _buildLinkedImageWidget({
  Key? key,
  required ImageNode node,
  required _EnclosingLink link,
  MarkdownFloatSide? floatSide,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  VoidCallback? onRequestLoadRemoteImages,
  TextStyle? textStyle,
}) {
  return _InlineLink(
    key: key,
    link: link,
    theme: theme,
    ring: floatSide == null ? null : _LinkFocusRing.float(floatSide, theme),
    content: (BuildContext context, FocusNode? Function() focusNode) {
      final _LinkedImage image = _requestLinkedImage(
        context,
        node,
        link,
        delegates: delegates,
        urlPolicy: urlPolicy,
        remoteImagesApproved: remoteImagesApproved,
        textStyle: textStyle,
      );
      final bool besideLink =
          !link.insideBlockLinkTarget && _drawsHeldBackCard(image);
      return (
        child: _withImageTitle(
          (Key? _) => _drawLinkedImage(
            context: context,
            node: node,
            link: link,
            image: image,
            theme: theme,
            delegates: delegates,
            onRequestLoadRemoteImages: onRequestLoadRemoteImages,
            siblingLink: besideLink
                ? (link: link, focusNode: focusNode())
                : null,
          ),
          node,
          theme,
        ),
        mode: besideLink
            ? _LinkNodeMode.siblings
            : link.focusHeldOutside
            ? _LinkNodeMode.inRunLink
            : _LinkNodeMode.merged,
      );
    },
  );
}

/// Whether the image [node], drawn outside any link, may draw a focus stop:
/// a builder of [delegates] draws it, or it waits for approval behind the
/// held-back card's Load remote images button.
bool unlinkedImageMayDrawStop(
  ImageNode node, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
}) =>
    _imageBuildersSet(delegates) ||
    _waitsForApproval(
      node.destination,
      delegates: delegates,
      urlPolicy: urlPolicy,
      remoteImagesApproved: remoteImagesApproved,
    );

/// [unlinkedImageMayDrawStop] for the picture [node], read for each source
/// it may draw in either brightness, with HTML resolved or not.
bool unlinkedPictureMayDrawStop(
  PictureInlineNode node, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
}) {
  if (_imageBuildersSet(delegates)) {
    return true;
  }
  for (final String source in <String>{
    selectPictureSource(node, Brightness.light),
    selectPictureSource(node, Brightness.dark),
    node.lightSource.isNotEmpty ? node.lightSource : node.darkSource,
    node.darkSource.isNotEmpty ? node.darkSource : node.lightSource,
  }) {
    if (_waitsForApproval(
      source,
      delegates: delegates,
      urlPolicy: urlPolicy,
      remoteImagesApproved: remoteImagesApproved,
    )) {
      return true;
    }
  }
  return false;
}

bool _imageBuildersSet(MarkdownBuilderDelegates delegates) =>
    delegates.imageRequestBuilder != null || delegates.imageBuilder != null;

bool _waitsForApproval(
  String destination, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
}) =>
    _resolveImageDestination(
      destination,
      delegates: delegates,
      urlPolicy: urlPolicy,
      remoteImagesApproved: remoteImagesApproved,
    ).refusal ==
    MarkdownImageRefusal.remoteNeedsApproval;

/// The one judgement of an image's destination: [ImageNode.destination]
/// stripped of control characters and whitespace, whether it is remote, and
/// why the engine would not draw it (`null` when it would).
({String destination, bool isRemote, MarkdownImageRefusal? refusal})
_resolveImage(
  ImageNode node, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
}) => _resolveImageDestination(
  node.destination,
  delegates: delegates,
  urlPolicy: urlPolicy,
  remoteImagesApproved: remoteImagesApproved,
);

/// [_resolveImage] for an image whose destination is [written].
({String destination, bool isRemote, MarkdownImageRefusal? refusal})
_resolveImageDestination(
  String written, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
}) {
  final String destination = stripUrlControlAndWhitespace(written);
  final MarkdownUrlPolicy imagePolicy = delegates.imageUrlPolicy ?? urlPolicy;
  final bool disallowed =
      destination.isEmpty || !imagePolicy.isAllowed(destination);
  final bool isRemote =
      !disallowed && MarkdownBuilderDelegates.isRemoteImageUrl(destination);
  return (
    destination: destination,
    isRemote: isRemote,
    refusal: disallowed
        ? MarkdownImageRefusal.disallowedUrl
        : _remoteRefusal(
            delegates,
            isRemote: isRemote,
            remoteImagesApproved: remoteImagesApproved,
          ),
  );
}

MarkdownImageRefusal? _remoteRefusal(
  MarkdownBuilderDelegates delegates, {
  required bool isRemote,
  required bool remoteImagesApproved,
}) {
  if (!isRemote) {
    return null;
  }
  if (delegates.imagePolicy == MarkdownImagePolicy.block) {
    return MarkdownImageRefusal.remoteBlocked;
  }
  if (delegates.imagePolicy == MarkdownImagePolicy.ask &&
      !remoteImagesApproved) {
    return MarkdownImageRefusal.remoteNeedsApproval;
  }
  return null;
}

/// Draws the engine's own image, or its placeholder card for [refusal].
///
/// Inside a live [link] the decoded image is part of the link's node: it
/// carries a plain label from [_linkedImageName] and no image flag, since a
/// platform that gives a node one role would announce an image and drop the
/// link. An image with an empty alt in a link that has words is decorative
/// and carries no label, so the link is read once, by its words.
/// [siblingLink] is set only for the held-back card that is the link's
/// outermost widget, which then carries the link itself.
Widget _drawImage({
  Key? key,
  required BuildContext context,
  required ImageNode node,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required String destination,
  required bool isRemote,
  required MarkdownImageRefusal? refusal,
  VoidCallback? onRequestLoadRemoteImages,
  _EnclosingLink? link,
  _SiblingLink? siblingLink,
}) {
  switch (refusal) {
    case MarkdownImageRefusal.disallowedUrl:
      return percentSizedImage(
        null,
        node,
        _buildImagePlaceholder(
          node: node,
          theme: theme,
          fallbackTitle: 'Image blocked',
          subtitle: 'Disallowed URL scheme',
        ),
        key: key,
        theme: theme,
      );
    case MarkdownImageRefusal.remoteBlocked:
      return percentSizedImage(
        null,
        node,
        _buildImagePlaceholder(
          node: node,
          theme: theme,
          fallbackTitle: 'Remote image blocked',
          subtitle: _displayHostOrPath(destination),
        ),
        key: key,
        theme: theme,
      );
    case MarkdownImageRefusal.remoteNeedsApproval:
      return percentSizedImage(
        null,
        node,
        _ImagePlaceholderCard(
          theme: theme,
          title: node.alt.isNotEmpty ? node.alt : 'Remote image',
          subtitle: _displayHostOrPath(destination),
          allowLoadAction: true,
          link: siblingLink,
          onLoadPressed: () {
            delegates.onLoadRemoteImages?.call();
            if (delegates.onLoadRemoteImages == null) {
              onRequestLoadRemoteImages?.call();
            }
          },
        ),
        key: key,
        theme: theme,
      );
    case null:
      break;
  }

  final MarkdownImageBuilder? customBuilder = delegates.imageBuilder;
  if (customBuilder != null) {
    return Builder(
      key: key,
      builder: (BuildContext scopedContext) =>
          customBuilder(scopedContext, node),
    );
  }

  final double? fraction = markdownPercentFraction(node.widthText);
  final BoxFit fit = markdownImageFit(node);
  final String? semanticLabel = link != null || node.alt.isEmpty
      ? null
      : node.alt;
  // The label goes on the frame, not around the Image: errorBuilder's card
  // is returned without the frame builder and names itself.
  final String? linkedName = link == null ? null : _linkedImageName(node, link);
  final ImageFrameBuilder? linkedFrame = linkedName == null
      ? null
      : _linkedImageFrame(linkedName);

  if (destination.toLowerCase().startsWith('data:image/')) {
    final Uint8List? bytes = _decodeSafeDataImage(destination);
    if (bytes != null) {
      final Image image = Image.memory(
        bytes,
        fit: fit,
        semanticLabel: semanticLabel,
        excludeFromSemantics: link != null,
        frameBuilder: linkedFrame,
        errorBuilder:
            (BuildContext ctx, Object error, StackTrace? stackTrace) =>
                _buildImagePlaceholder(
                  node: node,
                  theme: theme,
                  fallbackTitle: 'Invalid image data',
                  subtitle: 'Unable to decode inline image',
                ),
      );
      return percentSizedImage(fraction, node, image, key: key, theme: theme);
    }
  }

  if (isRemote) {
    final String normalizedUrl = destination.startsWith('//')
        ? 'https:$destination'
        : destination;
    final Image image = Image.network(
      normalizedUrl,
      fit: fit,
      semanticLabel: semanticLabel,
      excludeFromSemantics: link != null,
      frameBuilder: linkedFrame,
      errorBuilder: (BuildContext ctx, Object error, StackTrace? stackTrace) =>
          _buildImagePlaceholder(
            node: node,
            theme: theme,
            fallbackTitle: 'Image unavailable',
            subtitle: _displayHostOrPath(normalizedUrl),
          ),
    );
    return percentSizedImage(fraction, node, image, key: key, theme: theme);
  }

  return percentSizedImage(
    null,
    node,
    _buildImagePlaceholder(
      node: node,
      theme: theme,
      fallbackTitle: 'Local image',
      subtitle: destination,
    ),
    key: key,
    theme: theme,
  );
}

/// The name of the engine's decoded image inside [link]: its alt, else
/// `null` when the link has words of its own, else the image's title, else
/// the link's title, else the link's destination as written.
///
/// It follows how a browser names a link from its content: an image with an
/// empty alt is decorative and adds nothing to a link that has words, which
/// its own words name, so the image takes no name and no node of its own;
/// in a link that has none it falls back to its title, then the link to its
/// own title, and a screen reader speaks the address of a link with no name
/// at all. The link's text is [_EnclosingLink.text], built once for the
/// link.
String? _linkedImageName(ImageNode node, _EnclosingLink link) {
  if (node.alt.isNotEmpty) {
    return node.alt;
  }
  if (link.text.isNotEmpty) {
    return null;
  }
  final String? imageTitle = node.title;
  if (imageTitle != null && imageTitle.isNotEmpty) {
    return imageTitle;
  }
  final String? linkTitle = link.node.title;
  if (linkTitle != null && linkTitle.isNotEmpty) {
    return linkTitle;
  }
  return link.destination;
}

final RegExp _whitespaceRun = RegExp(r'\s+');

/// The text [_EnclosingLink.text] holds for a link whose content is [nodes].
String _buildLinkText(List<MarkdownInlineNode> nodes) {
  assert(() {
    _debugLinkTextBuilds++;
    return true;
  }());
  final StringBuffer text = StringBuffer();
  _writeLinkText(text, nodes);
  return text.toString().trim().replaceAll(_whitespaceRun, ' ');
}

/// Writes the plain text [nodes] give a link's name: each node's own plain
/// text, but none for a footnote reference.
void _writeLinkText(StringBuffer out, List<MarkdownInlineNode> nodes) {
  for (final MarkdownInlineNode node in nodes) {
    switch (node) {
      case FootnoteRefNode():
        break;
      case EmphasisNode(:final List<MarkdownInlineNode> children) ||
          StrongNode(:final List<MarkdownInlineNode> children) ||
          StrikethroughNode(:final List<MarkdownInlineNode> children) ||
          HighlightNode(:final List<MarkdownInlineNode> children) ||
          SubscriptNode(:final List<MarkdownInlineNode> children) ||
          SuperscriptNode(:final List<MarkdownInlineNode> children) ||
          LinkNode(:final List<MarkdownInlineNode> children) ||
          KbdInlineNode(:final List<MarkdownInlineNode> children) ||
          AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
          AnchorInlineNode(:final List<MarkdownInlineNode> children):
        _writeLinkText(out, children);
      default:
        out.write(node.toPlainText());
    }
  }
}

/// Labels every frame of a linked image, the loading one included, with
/// [name] as a plain label that is neither a container nor an image.
ImageFrameBuilder _linkedImageFrame(String name) =>
    (BuildContext _, Widget child, int? _, bool _) =>
        Semantics(label: name, child: child);

/// The link a held-back card carries itself when it is the link's outermost
/// widget, with the focus node of the link's [FocusableActionDetector].
typedef _SiblingLink = ({_EnclosingLink link, FocusNode? focusNode});

Widget _buildImagePlaceholder({
  required ImageNode node,
  required MarkdownThemeData theme,
  required String fallbackTitle,
  required String subtitle,
}) {
  if (node.alt.isNotEmpty && node.alt.trim().isEmpty) {
    return _BrokenImageGlyph(theme: theme);
  }
  return _ImagePlaceholderCard(
    theme: theme,
    title: node.alt.isNotEmpty ? node.alt : fallbackTitle,
    subtitle: subtitle,
    allowLoadAction: false,
  );
}

final class _BrokenImageGlyph extends StatelessWidget {
  const _BrokenImageGlyph({required this.theme});

  final MarkdownThemeData theme;

  @override
  Widget build(BuildContext context) {
    return MarkdownImagePlaceholderBox(
      child: SelectionContainer.disabled(
        child: SizedBox(
          width: 16.0,
          height: 16.0,
          child: CustomPaint(
            painter: _BrokenImageGlyphPainter(
              strokeColor: theme.muted,
              borderColor: theme.border,
              borderWidth: theme.chromeMetrics.cardBorderWidth,
            ),
          ),
        ),
      ),
    );
  }
}

final class _BrokenImageGlyphPainter extends CustomPainter {
  const _BrokenImageGlyphPainter({
    required this.strokeColor,
    required this.borderColor,
    required this.borderWidth,
  });

  static const double _glyphStrokeWidth = 1.2;

  final Color strokeColor;
  final Color borderColor;
  final double borderWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (themeDrawsLine(borderWidth)) {
      final Paint framePaint = Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = borderWidth;
      final double inset = borderWidth * 0.5;
      final double frameWidth = size.width > borderWidth
          ? size.width - borderWidth
          : 0.0;
      final double frameHeight = size.height > borderWidth
          ? size.height - borderWidth
          : 0.0;
      final Rect frame = Rect.fromLTWH(inset, inset, frameWidth, frameHeight);
      canvas.drawRRect(
        RRect.fromRectAndRadius(frame, const Radius.circular(2.0)),
        framePaint,
      );
    }
    if (themeDrawsLine(_glyphStrokeWidth)) {
      final Paint glyphPaint = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = _glyphStrokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final Path mountain = Path()
        ..moveTo(3.0, size.height - 3.5)
        ..lineTo(6.2, size.height - 7.5)
        ..lineTo(9.0, size.height - 5.0)
        ..lineTo(11.0, size.height - 6.8)
        ..lineTo(size.width - 3.0, size.height - 3.5);
      canvas.drawPath(mountain, glyphPaint);
      canvas.drawLine(
        Offset(size.width - 3.0, 3.0),
        Offset(3.0, size.height - 3.0),
        glyphPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_BrokenImageGlyphPainter oldDelegate) =>
      strokeColor != oldDelegate.strokeColor ||
      borderColor != oldDelegate.borderColor ||
      borderWidth != oldDelegate.borderWidth;
}

final class _ImagePlaceholderCard extends StatelessWidget {
  const _ImagePlaceholderCard({
    required this.theme,
    required this.title,
    required this.subtitle,
    required this.allowLoadAction,
    this.onLoadPressed,
    this.link,
  });

  final MarkdownThemeData theme;
  final String title;
  final String subtitle;
  final bool allowLoadAction;
  final VoidCallback? onLoadPressed;

  /// The enclosing link, set only for a held-back card that is its link's
  /// outermost widget. The title is then the link's node and the Load button
  /// a node beside it, as HTML puts no control inside a link.
  final _SiblingLink? link;

  @override
  Widget build(BuildContext context) {
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final _SiblingLink? link = this.link;
    return MarkdownImagePlaceholderBox(
      child: SelectionContainer.disabled(
        child: Semantics(
          container: link == null,
          label: link == null ? title : null,
          child: Container(
            padding:
                chrome.imagePlaceholderPaddingHorizontal == 12.0 &&
                    chrome.imagePlaceholderPaddingVertical == 10.0
                ? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0)
                : EdgeInsets.symmetric(
                    horizontal: chrome.imagePlaceholderPaddingHorizontal,
                    vertical: chrome.imagePlaceholderPaddingVertical,
                  ),
            decoration: BoxDecoration(
              color: theme.codeBackground,
              borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
              border: themeBorderAll(theme.border, chrome.cardBorderWidth),
            ),
            child: Wrap(
              spacing: chrome.imagePlaceholderWrapSpacing,
              runSpacing: chrome.imagePlaceholderWrapRunSpacing,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                _titleNode(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        title,
                        style: TextStyle(
                          color: theme.foreground,
                          fontSize:
                              theme.fontSize *
                              chrome.imagePlaceholderTitleFontScale,
                          fontWeight: FontWeight.w600,
                          fontFamily: theme.fontFamily,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: TextStyle(
                            color: theme.muted,
                            fontSize:
                                theme.fontSize *
                                chrome.imagePlaceholderSubtitleFontScale,
                            fontFamily: theme.fontFamily,
                          ),
                        ),
                    ],
                  ),
                ),
                if (allowLoadAction)
                  MarkdownInteractiveAction(
                    onActivate: onLoadPressed,
                    semanticLabel: 'Load remote images',
                    focusBorderColor: theme.accent,
                    focusBorderWidth: chrome.focusBorderWidth,
                    borderRadius: BorderRadius.circular(
                      chrome.imagePlaceholderActionBorderRadius,
                    ),
                    child: Container(
                      padding:
                          chrome.imagePlaceholderActionPaddingHorizontal ==
                                  10.0 &&
                              chrome.imagePlaceholderActionPaddingVertical ==
                                  5.0
                          ? const EdgeInsets.symmetric(
                              horizontal: 10.0,
                              vertical: 5.0,
                            )
                          : EdgeInsets.symmetric(
                              horizontal: chrome
                                  .imagePlaceholderActionPaddingHorizontal,
                              vertical:
                                  chrome.imagePlaceholderActionPaddingVertical,
                            ),
                      decoration: BoxDecoration(
                        color: theme.accent.withValues(
                          alpha: chrome.imagePlaceholderActionFillAlpha,
                        ),
                        borderRadius: BorderRadius.circular(
                          chrome.imagePlaceholderActionBorderRadius,
                        ),
                        border: Border.all(
                          color: theme.accent.withValues(
                            alpha: chrome.imagePlaceholderActionBorderAlpha,
                          ),
                        ),
                      ),
                      child: Text(
                        'Load remote images',
                        style: TextStyle(
                          color: theme.accent,
                          fontSize:
                              theme.fontSize *
                              chrome.imagePlaceholderActionFontScale,
                          fontWeight: FontWeight.w600,
                          fontFamily: theme.fontFamily,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The card's title: alone it lies inside the card's own node; with [link]
  /// it is the link's node, named by the title.
  Widget _titleNode(Widget column) {
    final _SiblingLink? link = this.link;
    if (link == null) {
      return ExcludeSemantics(child: column);
    }
    final VoidCallback? onTap = link.link.onTap;
    final FocusNode? focusNode = link.focusNode;
    Widget titleLink() {
      // The same focus values Focus gives its own semantics, so the link's
      // node offers the same focus in this mode as in the merged one.
      final bool canFocus =
          onTap != null && focusNode != null && focusNode.canRequestFocus;
      return Semantics(
        container: true,
        link: true,
        linkUrl: link.link.url,
        onTap: onTap,
        label: title,
        focusable: canFocus,
        focused: canFocus ? focusNode.hasPrimaryFocus : null,
        onFocus: canFocus && defaultTargetPlatform != TargetPlatform.iOS
            ? focusNode.requestFocus
            : null,
        child: ExcludeSemantics(child: column),
      );
    }

    if (focusNode == null) {
      return titleLink();
    }
    return ListenableBuilder(
      listenable: focusNode,
      builder: (BuildContext _, Widget? _) => titleLink(),
    );
  }
}

final RegExp _rawImgTagPattern = RegExp(
  r'''^<img\b([^>]*)/?>$''',
  caseSensitive: false,
);
final RegExp _rawHtmlAttrPattern = RegExp(
  r'''([a-zA-Z_:][a-zA-Z0-9_:\-.]*)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?''',
);

/// Extracts an [ImageNode] when [rawHtml] is a standalone HTML `<img>` tag.
ImageNode? tryParseHtmlImageTag(String rawHtml, {bool resolveHtml = false}) {
  final RegExpMatch? tagMatch = _rawImgTagPattern.firstMatch(rawHtml.trim());
  if (tagMatch == null) {
    return null;
  }
  final String attrs = tagMatch.group(1) ?? '';
  final HtmlTokenProfile profile = htmlTokenProfileFor(
    resolveHtml: resolveHtml,
  );
  String? src;
  String alt = '';
  String? title;
  int? width;
  int? height;

  for (final RegExpMatch match in _rawHtmlAttrPattern.allMatches(attrs)) {
    final String name = (match.group(1) ?? '').toLowerCase();
    final String value = decodeRawHtmlEntities(
      match.group(2) ?? match.group(3) ?? match.group(4) ?? '',
      profile,
      attribute: true,
    );
    switch (name) {
      case 'src':
        src = value;
      case 'alt':
        alt = value;
      case 'title':
        title = value;
      case 'width':
        final int? parsedWidth = int.tryParse(value.trim());
        if (parsedWidth != null && parsedWidth > 0) {
          width = parsedWidth;
        }
      case 'height':
        final int? parsedHeight = int.tryParse(value.trim());
        if (parsedHeight != null && parsedHeight > 0) {
          height = parsedHeight;
        }
    }
  }

  if (src == null || src.trim().isEmpty) {
    return null;
  }
  return ImageNode(
    destination: src,
    alt: alt,
    title: title,
    width: width,
    height: height,
  );
}

String _inlinesSliceToPlainText(
  List<MarkdownInlineNode> nodes,
  int start,
  int end,
) {
  if (start >= end) {
    return '';
  }
  if (end - start == 1) {
    return nodes[start].toPlainText();
  }
  final StringBuffer out = StringBuffer();
  for (int i = start; i < end; i++) {
    out.write(nodes[i].toPlainText());
  }
  return out.toString();
}

TextDecoration _combineDecoration(
  TextDecoration? existing,
  TextDecoration addition,
) {
  if (existing == null || existing == TextDecoration.none) {
    return addition;
  }
  return TextDecoration.combine(<TextDecoration>[existing, addition]);
}

String _displayHostOrPath(String url) {
  final Uri? uri = Uri.tryParse(url.startsWith('//') ? 'https:$url' : url);
  if (uri != null && uri.host.isNotEmpty) {
    return uri.host;
  }
  return url;
}

/// Opacity of the title tooltip's fill, drawn in the theme's text colour so
/// the pill contrasts with the page in either brightness.
const double _titleTooltipFillAlpha = 0.9;

/// The fill of the tooltip that shows a title (of an abbreviation, a link or
/// an image) in [theme].
Color _titleTooltipFill(MarkdownThemeData theme) =>
    theme.foreground.withValues(alpha: _titleTooltipFillAlpha);

/// The text style of the tooltip that shows a title in [theme].
TextStyle _titleTooltipTextStyle(MarkdownThemeData theme) => TextStyle(
  color: theme.effectivePageBackground,
  fontSize: theme.fontSize * _titleTooltipFontScale,
  fontFamily: theme.fontFamily,
);

/// [image] with [node]'s title shown as a browser shows an image's `title`
/// ([MarkdownTitleTooltip]), keyed [key]; [image] keyed [key] alone when the
/// image has no title.
///
/// The title is the tooltip of a node of its own only for an image named by
/// its alt: an empty alt makes the image decorative, so it adds no node, and
/// inside a link with no words the title already names the link.
Widget _withImageTitle(
  Widget Function(Key? key) image,
  ImageNode node,
  MarkdownThemeData theme, {
  Key? key,
}) {
  final String? title = node.title;
  if (title == null || title.isEmpty) {
    return image(key);
  }
  return MarkdownTitleTooltip(
    key: key,
    title: title,
    backgroundColor: _titleTooltipFill(theme),
    textStyle: _titleTooltipTextStyle(theme),
    includeSemantics: node.alt.isNotEmpty,
    child: image(null),
  );
}

/// The space above a bullet list drawn as an inline block in a footnote,
/// before the list metrics' scale: GitHub's 16-px top margin on such a list.
const double _footnoteInlineListTopMargin = 16.0;

/// Size of the title tooltip's text relative to the body font size.
const double _titleTooltipFontScale = 0.75;

const int _maxDataImageCacheEntries = 64;
const int _maxCachedDataImageBytes = 512 * 1024;
final Map<String, Uint8List> _decodedDataImageCache = <String, Uint8List>{};

Uint8List? _decodeSafeDataImage(String dataUrl) {
  final Uint8List? cached = _decodedDataImageCache.remove(dataUrl);
  if (cached != null) {
    _decodedDataImageCache[dataUrl] = cached;
    return cached;
  }
  try {
    final UriData data = UriData.parse(dataUrl);
    final Uint8List bytes = data.contentAsBytes();
    if (bytes.length <= _maxCachedDataImageBytes) {
      if (_decodedDataImageCache.length >= _maxDataImageCacheEntries) {
        _decodedDataImageCache.remove(_decodedDataImageCache.keys.first);
      }
      _decodedDataImageCache[dataUrl] = bytes;
    }
    return bytes;
  } on FormatException {
    return null;
  }
}

bool _stringListEquals(List<String> a, List<String> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
