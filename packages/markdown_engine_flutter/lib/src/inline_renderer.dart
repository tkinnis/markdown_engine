import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
// Keeps Tooltip compatibility with Flutter 3.32-3.50+ callers.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' show Tooltip;
import 'package:flutter/rendering.dart'
    show RenderProxyBox, SemanticsConfiguration;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show rawAnchorHasExplicitId, rawLinkAnchorId, rawLinkAnchorName;
// ignore: implementation_imports
import 'package:markdown_engine/src/entities.dart' show decodeRawHtmlEntities;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlTokenProfile, htmlTokenProfileFor;
// ignore: implementation_imports
import 'package:markdown_engine/src/security.dart'
    show SrcsetCandidate, parseSrcsetCandidates;
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode.dart' show isHtmlAsciiWhitespace;
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode_bidi.dart'
    show
        firstStrongDirection,
        neutralContextDirection,
        neutralContextEuropeanNumber;

import 'built_in_math.dart';
import 'controller.dart';
import 'delegates.dart';
import 'fast_text.dart';
import 'image_sizing.dart';
import 'link_resolver.dart';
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

  @override
  Widget build(BuildContext context) {
    final VoidCallback? onActivate = widget.onActivate;
    return Semantics(
      container: true,
      button: widget.isButton ? true : null,
      link: widget.isLink ? true : null,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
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
                ? BoxDecoration(
                    borderRadius:
                        widget.borderRadius ??
                        (widget.focusBorderRadius == 4.0
                            ? const BorderRadius.all(Radius.circular(4.0))
                            : BorderRadius.circular(widget.focusBorderRadius)),
                    border: Border.all(
                      color: widget.focusBorderColor,
                      width: widget.focusBorderWidth,
                    ),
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
/// destination as written (trimmed), its parsed address and its activation,
/// `null` when the link has no action.
///
/// Every widget built inside the link shares one instance, so the link's
/// [text] is built once for all of them. Two links with the same four fields
/// are equal, which lets a semantics node handed an equal link skip its
/// update.
final class _EnclosingLink {
  _EnclosingLink({
    required this.node,
    required this.destination,
    required this.url,
    required this.onTap,
  });

  final LinkNode node;
  final String destination;
  final Uri? url;
  final VoidCallback? onTap;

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
      other.onTap == onTap;

  @override
  int get hashCode => Object.hash(node, destination, url, onTap);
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
  /// linked widget other than the two below.
  merged,

  /// The link's semantics contribute nothing here: the content draws the
  /// link's node itself, with a control beside it. Only the engine's
  /// held-back card that is its link's outermost widget.
  siblings,

  /// The link is a node of its own around the content that does not merge
  /// what is below it: the content's plain labels name it and its focus joins
  /// it, while a node below that is a boundary of its own (a footnote
  /// reference, the engine's held-back card, a builder's container) stays a
  /// node inside the link's node. Only a linked `<sub>` or `<sup>` that holds
  /// a footnote reference or the engine's held-back card.
  container,
}

/// The content of an [_InlineLink]: the widget, built in the link's context
/// with the focus node of its [FocusableActionDetector] (`null` while the
/// link has no action), and the mode its semantics node takes.
typedef _LinkContentBuilder = ({Widget child, _LinkNodeMode mode}) Function(
  BuildContext context,
  FocusNode? focusNode,
);

/// A live link around one inline widget: pointer, keyboard and semantics
/// activation, the click cursor, and the link's semantics node.
///
/// It is one widget type in every [_LinkNodeMode], and its focus node lives
/// in its state, so a change of mode (an image approved, or a builder's
/// output changing) changes only properties: the [FocusableActionDetector]
/// and its focus node stay mounted, and keyboard focus on the link survives.
final class _InlineLink extends StatefulWidget {
  const _InlineLink({required this.link, required this.content});

  final _EnclosingLink link;
  final _LinkContentBuilder content;

  @override
  State<_InlineLink> createState() => _InlineLinkState();
}

final class _InlineLinkState extends State<_InlineLink> {
  static const Map<ShortcutActivator, Intent> _activateShortcuts =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      };

  FocusNode? _focusNode;

  @override
  void dispose() {
    _focusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final _EnclosingLink link = widget.link;
    final VoidCallback? onTap = link.onTap;
    final FocusNode? focusNode = onTap == null
        ? _focusNode
        : (_focusNode ??= FocusNode(debugLabel: 'Markdown link'));
    final (:Widget child, :_LinkNodeMode mode) = widget.content(
      context,
      focusNode,
    );
    Widget current = child;
    if (onTap != null) {
      current = FocusableActionDetector(
        focusNode: focusNode,
        includeFocusSemantics: mode != _LinkNodeMode.siblings,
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
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          // The link's node carries the tap itself: a second tap below a
          // container link would form a node of its own.
          excludeFromSemantics: true,
          child: DefaultSelectionStyle.merge(
            mouseCursor: SystemMouseCursors.click,
            child: current,
          ),
        ),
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

final class _RenderLinkSemantics extends RenderProxyBox {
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
    if (_mode == _LinkNodeMode.siblings) {
      return;
    }
    // A boundary keeps the link's flags out of the paragraph's own node.
    config
      ..isSemanticBoundary = true
      ..isMergingSemanticsOfDescendants = _mode == _LinkNodeMode.merged
      ..isLink = true
      ..linkUrl = _link.url;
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

/// Builds a pure [InlineSpan] and plain-text string for a verified-simple
/// [nodes] list (caller must ensure [canBuildFastSimpleInlines] is `true`).
({InlineSpan span, String plainText}) buildFastSimpleInlineSpan(
  List<MarkdownInlineNode> nodes,
  TextStyle effectiveStyle,
  MarkdownThemeData theme, {
  TextStyle? cachedCodeSpanStyle,
  bool softBreakAsHardBreak = false,
}) {
  if (nodes.isEmpty) {
    return (span: TextSpan(text: '', style: effectiveStyle), plainText: '');
  }
  if (nodes.length == 1) {
    final MarkdownInlineNode single = nodes.first;
    switch (single) {
      case TextNode():
        return (
          span: TextSpan(text: single.text, style: effectiveStyle),
          plainText: single.text,
        );
      case SoftBreakNode():
        final String softBreak = softBreakAsHardBreak ? '\n' : ' ';
        return (
          span: TextSpan(text: softBreak, style: effectiveStyle),
          plainText: softBreak,
        );
      case HardBreakNode():
      case InlineBreakNode():
        return (
          span: TextSpan(text: '\n', style: effectiveStyle),
          plainText: '\n',
        );
      case CodeSpanNode():
        final TextStyle codeStyle =
            cachedCodeSpanStyle ??
            _deriveFastCodeSpanStyle(effectiveStyle, theme);
        return (
          span: TextSpan(text: single.literal, style: codeStyle),
          plainText: single.literal,
        );
      case StrongNode():
        if (single.children.length == 1 && single.children.first is TextNode) {
          final String text = (single.children.first as TextNode).text;
          return (
            span: TextSpan(
              text: text,
              style: effectiveStyle.copyWith(fontWeight: FontWeight.w700),
            ),
            plainText: text,
          );
        }
      case EmphasisNode():
        if (single.children.length == 1 && single.children.first is TextNode) {
          final String text = (single.children.first as TextNode).text;
          return (
            span: TextSpan(
              text: text,
              style: effectiveStyle.copyWith(fontStyle: FontStyle.italic),
            ),
            plainText: text,
          );
        }
      default:
        break;
    }
  }

  final StringBuffer plainBuffer = StringBuffer();
  final _FastInlineWsState wsState = _FastInlineWsState();
  final List<InlineSpan> spans = _buildSimpleInlineChildren(
    nodes,
    effectiveStyle,
    theme,
    plainBuffer,
    wsState,
    cachedCodeSpanStyle: cachedCodeSpanStyle,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  return (
    span: TextSpan(style: effectiveStyle, children: spans),
    plainText: plainBuffer.toString(),
  );
}

final class _FastInlineWsState {
  bool afterLineBreak = false;
}

String _stripLeadingAsciiSpaceOrTab(String text) {
  final int len = text.length;
  int i = 0;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu != 0x20 && cu != 0x09) {
      break;
    }
    i++;
  }
  return i == 0 ? text : text.substring(i);
}

bool _endsWithAsciiSpaceOrTab(String text) {
  if (text.isEmpty) {
    return false;
  }
  final int cu = text.codeUnitAt(text.length - 1);
  return cu == 0x20 || cu == 0x09;
}

TextStyle _deriveFastCodeSpanStyle(TextStyle base, MarkdownThemeData theme) {
  final double baseSize = base.fontSize ?? theme.fontSize;
  return base.copyWith(
    fontFamily: theme.effectiveCodeFontFamily,
    fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
    fontSize: baseSize * theme.chromeMetrics.inlineCodeFontScale,
    color: theme.resolveInlineCodeForeground(base.color),
    backgroundColor: theme.effectiveInlineCodeBackground,
  );
}

void _appendStyledSimpleSpan(
  List<InlineSpan> result,
  List<MarkdownInlineNode> children,
  TextStyle childStyle,
  MarkdownThemeData theme,
  StringBuffer plainBuffer,
  _FastInlineWsState wsState, {
  bool softBreakAsHardBreak = false,
}) {
  if (children.length == 1) {
    final MarkdownInlineNode single = children.first;
    switch (single) {
      case TextNode():
        final String text = wsState.afterLineBreak
            ? _stripLeadingAsciiSpaceOrTab(single.text)
            : single.text;
        if (text.isNotEmpty) {
          wsState.afterLineBreak = false;
          plainBuffer.write(text);
          result.add(TextSpan(text: text, style: childStyle));
        }
        return;
      case SoftBreakNode():
        if (softBreakAsHardBreak) {
          wsState.afterLineBreak = true;
          plainBuffer.write('\n');
          result.add(TextSpan(text: '\n', style: childStyle));
        } else if (!wsState.afterLineBreak) {
          plainBuffer.write(' ');
          result.add(TextSpan(text: ' ', style: childStyle));
        }
        return;
      case HardBreakNode():
      case InlineBreakNode():
        wsState.afterLineBreak = true;
        plainBuffer.write('\n');
        result.add(TextSpan(text: '\n', style: childStyle));
        return;
      default:
        break;
    }
  }
  result.add(
    TextSpan(
      style: childStyle,
      children: _buildSimpleInlineChildren(
        children,
        childStyle,
        theme,
        plainBuffer,
        wsState,
        softBreakAsHardBreak: softBreakAsHardBreak,
      ),
    ),
  );
}

List<InlineSpan> _buildSimpleInlineChildren(
  List<MarkdownInlineNode> nodes,
  TextStyle style,
  MarkdownThemeData theme,
  StringBuffer plainBuffer,
  _FastInlineWsState wsState, {
  TextStyle? cachedCodeSpanStyle,
  bool softBreakAsHardBreak = false,
}) {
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
        final String text = wsState.afterLineBreak
            ? _stripLeadingAsciiSpaceOrTab(node.text)
            : node.text;
        if (text.isNotEmpty) {
          wsState.afterLineBreak = false;
          pushPlain(text);
        }
      case SoftBreakNode():
        if (softBreakAsHardBreak) {
          wsState.afterLineBreak = true;
          pushPlain('\n');
        } else if (!wsState.afterLineBreak) {
          pushPlain(' ');
        }
      case HardBreakNode():
      case InlineBreakNode():
        wsState.afterLineBreak = true;
        pushPlain('\n');
      case CodeSpanNode():
        wsState.afterLineBreak = false;
        flushPlain();
        plainBuffer.write(node.literal);
        final TextStyle codeStyle =
            cachedCodeSpanStyle ?? _deriveFastCodeSpanStyle(style, theme);
        result.add(TextSpan(text: node.literal, style: codeStyle));
      case EmphasisNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          style.copyWith(fontStyle: FontStyle.italic),
          theme,
          plainBuffer,
          wsState,
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
      case StrongNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          style.copyWith(fontWeight: FontWeight.w700),
          theme,
          plainBuffer,
          wsState,
          softBreakAsHardBreak: softBreakAsHardBreak,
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
          wsState,
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
      case HighlightNode():
        flushPlain();
        _appendStyledSimpleSpan(
          result,
          node.children,
          theme.resolveHighlightStyle(style),
          theme,
          plainBuffer,
          wsState,
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
      default:
        break;
    }
  }
  flushPlain();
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

/// Renders a list of [MarkdownInlineNode]s using [FastMarkdownText] when
/// [nodes] contains only simple text/style inlines and [trailingSpans] is empty,
/// or falls back to [MarkdownInlineText].
///
/// [chrome] is what the fast leaf draws around the text; the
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
  List<InlineSpan>? trailingSpans,
  SourceSpan? positionSpan,
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
  Object? selectionToken,
}) {
  if ((trailingSpans == null || trailingSpans.isEmpty) &&
      canBuildFastSimpleInlines(nodes)) {
    final MarkdownRenderEnvironment env =
        environment ?? MarkdownRenderEnvironment.resolve(context);
    final TextStyle effectiveStyle =
        effectiveStyleOverride ?? env.resolveTextStyle(baseStyle);
    final ({InlineSpan span, String plainText}) built =
        buildFastSimpleInlineSpan(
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
    trailingSpans: trailingSpans,
    positionSpan: positionSpan,
    resolveHtml: resolveHtml,
    softBreakAsHardBreak: softBreakAsHardBreak,
    selectionToken: selectionToken,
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
    this.trailingSpans,
    this.positionSpan,
    this.resolveHtml = false,
    this.softBreakAsHardBreak = false,
    this.selectionToken,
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

  /// Optional spans appended inline at the end of rendered [nodes].
  final List<InlineSpan>? trailingSpans;

  /// Optional enclosing block [SourceSpan] invalidating the inline render cache
  /// across position shifts when [nodes] is reused across shifts under
  /// `buildersReadPositionsLate: false`.
  final SourceSpan? positionSpan;

  /// Whether the active document was parsed with `MarkdownOptions.resolveHtml`.
  final bool resolveHtml;

  /// Whether soft line breaks render as hard line breaks.
  final bool softBreakAsHardBreak;

  /// See `RenderMarkdownParagraph.selectionToken`.
  final Object? selectionToken;

  @override
  State<MarkdownInlineText> createState() => _MarkdownInlineTextState();
}

final class _TrackedRecognizer {
  const _TrackedRecognizer(this.key, this.recognizer);

  final String key;
  final TapGestureRecognizer recognizer;
}

/// Maximum nesting depth of visual keycap boxes rendered for nested `<kbd>`
/// elements; deeper `<kbd>` nodes render as inline styled text spans.
const int _maxVisualKbdBoxDepth = 2;

/// An atom whose flank waits for the paragraph's text after it.
final class _DeferredFlank {
  _DeferredFlank(this.children, this.before, {this.markLaidOut = false});

  /// The children of the span that holds the atom; the flank marks go in
  /// around it.
  final List<InlineSpan> children;

  /// The context before the atom: +1, -1, or 0 when the paragraph direction
  /// decides.
  final int before;

  /// Whether the atom takes marks of the laid-out direction too, when that
  /// is its direction.
  final bool markLaidOut;

  /// The context after the atom, in the same values; it stays 0 when the
  /// atom ends its line or paragraph.
  int after = 0;
}

final class _InlineBuildAccumulator {
  _InlineBuildAccumulator(this.env);

  final MarkdownRenderEnvironment env;
  bool hasWidgetSpan = false;
  bool afterLineBreak = false;
  bool spaceBeforeDroppedHtml = false;
  bool trailingAsciiWs = false;

  /// The direction the text since the line start gives a neutral after it
  /// under rule N1: +1, -1, or 0 when the paragraph direction decides.
  int contextBefore = 0;

  /// The direction of the last strong letter since the line start, or 0;
  /// rule W7 resolves a European number by it.
  int lastStrongLetter = 0;

  /// The direction of the paragraph's first strong letter, 0 until one is
  /// recorded.
  int firstStrongLetter = 0;

  /// The atoms whose flank [finish] settles, in paragraph order.
  List<_DeferredFlank>? _deferred;

  /// The index in [_deferred] of the first atom whose context after it is
  /// not yet known; every atom after that one waits too.
  int _awaitingAfter = 0;

  /// The direction the paragraph is laid out in: +1 or -1.
  int get laidOutDirection => env.textDirection == TextDirection.rtl ? -1 : 1;

  /// The direction GitHub's `dir="auto"` gives the paragraph: its first
  /// strong letter's, else the laid-out direction.
  int get paragraphDirection =>
      firstStrongLetter != 0 ? firstStrongLetter : laidOutDirection;

  void recordText(String text) {
    if (text.isEmpty) {
      return;
    }
    afterLineBreak = false;
    spaceBeforeDroppedHtml = false;
    trailingAsciiWs = _endsWithAsciiSpaceOrTab(text);
    _recordBidiText(text);
  }

  void recordLineBreak() {
    afterLineBreak = true;
    spaceBeforeDroppedHtml = false;
    trailingAsciiWs = false;
    resolveAfter(0);
    contextBefore = 0;
    lastStrongLetter = 0;
  }

  void recordDroppedRawHtml() {
    if (trailingAsciiWs) {
      spaceBeforeDroppedHtml = true;
    }
  }

  void recordVisibleAtom({String? bidiText}) {
    afterLineBreak = false;
    spaceBeforeDroppedHtml = false;
    trailingAsciiWs = false;
    if (bidiText != null && bidiText.isNotEmpty) {
      _recordBidiText(bidiText);
    }
  }

  /// Records the content of an atom that [child] built at this point: its
  /// first strong letter is the paragraph's when the paragraph has none
  /// yet, as GitHub's `dir="auto"` reads the text inside a `kbd`, `sup` or
  /// `abbr`. The content stays out of the neutral context, since the atom
  /// is one neutral in the layout.
  void recordAtomContent(_InlineBuildAccumulator child) {
    if (firstStrongLetter == 0) {
      firstStrongLetter = child.firstStrongLetter;
    }
  }

  /// Holds [atom] in a span whose flank [finish] settles, with [before] as
  /// the context before it. An atom [awaitingAfter] takes the next context
  /// recorded as the context after it; any other one keeps 0. An atom that
  /// [markLaidOut] takes marks of the laid-out direction too, when that is
  /// its direction.
  InlineSpan defer(
    WidgetSpan atom,
    int before, {
    required bool awaitingAfter,
    bool markLaidOut = false,
  }) {
    final List<InlineSpan> children = <InlineSpan>[atom];
    final List<_DeferredFlank> deferred = _deferred ??= <_DeferredFlank>[];
    deferred.add(_DeferredFlank(children, before, markLaidOut: markLaidOut));
    if (!awaitingAfter) {
      assert(
        _awaitingAfter == deferred.length - 1,
        'An atom that does not wait follows no waiting atom.',
      );
      _awaitingAfter = deferred.length;
    }
    return TextSpan(children: children);
  }

  /// Sets [context] as the context after every atom still waiting for one.
  void resolveAfter(int context) {
    final List<_DeferredFlank>? deferred = _deferred;
    if (deferred == null) {
      return;
    }
    for (int i = _awaitingAfter; i < deferred.length; i++) {
      deferred[i].after = context;
    }
    _awaitingAfter = deferred.length;
  }

  /// Settles every deferred flank once the paragraph's last inline is
  /// built; the paragraph end is the context after the atoms still
  /// waiting. Rule N1 gives an atom its neighbours' direction when they
  /// agree and the paragraph direction otherwise, and the atom is flanked
  /// when that opposes the laid-out direction or the atom takes marks of
  /// the laid-out direction too.
  void finish() {
    final List<_DeferredFlank>? deferred = _deferred;
    if (deferred == null) {
      return;
    }
    _deferred = null;
    _awaitingAfter = 0;
    final int paragraph = paragraphDirection;
    final int laidOut = laidOutDirection;
    for (final _DeferredFlank flank in deferred) {
      final int before = flank.before != 0 ? flank.before : paragraph;
      final int after = flank.after != 0 ? flank.after : paragraph;
      final int direction = before == after ? before : paragraph;
      if (direction != laidOut || flank.markLaidOut) {
        final TextSpan mark = _flankMark(direction);
        flank.children
          ..insert(0, mark)
          ..add(mark);
      }
    }
  }

  void _recordBidiText(String text) {
    if (firstStrongLetter == 0) {
      firstStrongLetter = _firstStrongLetterIn(text);
    }
    final List<_DeferredFlank>? deferred = _deferred;
    if (deferred != null && _awaitingAfter < deferred.length) {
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

/// The direction of the first strong letter in [text], or 0.
int _firstStrongLetterIn(String text) {
  for (int i = 0; i < text.length; i++) {
    int cp = text.codeUnitAt(i);
    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.length) {
      final int low = text.codeUnitAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    final int direction = firstStrongDirection(cp);
    if (direction != 0) {
      return direction;
    }
  }
  return 0;
}

/// The mark that gives an atom [direction]: U+200F for right to left,
/// U+200E for left to right.
TextSpan _flankMark(int direction) => direction < 0
    ? const TextSpan(text: '\u200F')
    : const TextSpan(text: '\u200E');

/// [span] between two marks of [direction] when that opposes the laid-out
/// direction of [acc]'s paragraph or [markLaidOut] is true, else [span]
/// itself.
InlineSpan _flankedWith(
  WidgetSpan span,
  int direction,
  _InlineBuildAccumulator acc, {
  bool markLaidOut = false,
}) {
  if (direction == acc.laidOutDirection && !markLaidOut) {
    return span;
  }
  final TextSpan mark = _flankMark(direction);
  return TextSpan(children: <InlineSpan>[mark, span, mark]);
}

/// [span], an atom the layout holds as one neutral U+FFFC, flanked so it
/// lands where GitHub draws it.
///
/// Rule N1 resolves the atom from both neighbours: the context before it
/// and the context after it, each the direction of the nearest code point
/// with a neutral context (an Arabic number counting as R, a European number
/// resolved by rule W7) or the paragraph direction at a line or paragraph
/// end. When the neighbours agree, the atom takes their direction, and
/// otherwise the paragraph direction, which is GitHub's `dir="auto"`: the
/// first strong letter, else the laid-out direction. The atom is flanked
/// with U+200F or U+200E when that direction opposes the laid-out one. When
/// the paragraph direction is known to be the laid-out one and the context
/// before the atom does not oppose it, no flank can follow and the atom is
/// returned as it is; otherwise it waits for [_InlineBuildAccumulator.finish].
InlineSpan _flankVisibleWidgetSpan(
  WidgetSpan span,
  _InlineBuildAccumulator acc,
) {
  final int laidOut = acc.laidOutDirection;
  final int before = acc.contextBefore;
  final InlineSpan out = acc.firstStrongLetter == laidOut && before != -laidOut
      ? span
      : acc.defer(span, before, awaitingAfter: true);
  acc.recordVisibleAtom();
  return out;
}

/// [span], an atom GitHub draws as a European number (a footnote
/// reference's label), flanked by the direction rule W7 gives the number:
/// the last strong letter's since the line start, an R or AL keeping it a
/// number that sits in their right-to-left run, else the paragraph
/// direction. The number is the context after the atoms waiting before it
/// and the context before the next atom.
///
/// The layout reads the atom as a neutral, which rule N1 carries into an
/// opposing run on both sides of it. So when the context before the atom
/// opposes the laid-out direction, the atom takes marks of its direction
/// even when that is the laid-out one: `Hello ١٢٣[^1] שלום` keeps the
/// reference left to right after the digits, as a left-to-right number.
InlineSpan _flankEuropeanNumberSpan(
  WidgetSpan span,
  _InlineBuildAccumulator acc,
) {
  final int direction = acc.lastStrongLetter;
  final bool markLaidOut = acc.contextBefore == -acc.laidOutDirection;
  acc.resolveAfter(direction);
  acc.contextBefore = direction;
  final InlineSpan out;
  if (direction != 0) {
    out = _flankedWith(span, direction, acc, markLaidOut: markLaidOut);
  } else if (acc.firstStrongLetter != 0) {
    out = _flankedWith(
      span,
      acc.firstStrongLetter,
      acc,
      markLaidOut: markLaidOut,
    );
  } else {
    out = acc.defer(span, 0, awaitingAfter: false, markLaidOut: markLaidOut);
  }
  acc.recordVisibleAtom();
  return out;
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
/// to [base] gives, the earliest opened first, and a closing tag closes the
/// latest opened open tag of its kind, wherever it is. Only a tag that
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

  /// The number of tags opened so far.
  int _opened = 0;

  /// The style of the content inside every open tag.
  TextStyle get style => _top?.style ?? base;

  /// Opens [tag].
  void push(_InlineHtmlStyleTag tag) {
    final TextStyle current = style;
    final List<_InlineHtmlStyleLevel> open = _open[tag.index];
    final _InlineHtmlStyleLevel level = _InlineHtmlStyleLevel(
      tag,
      _opened++,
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

  /// Closes the latest opened open [tag], or answers false when none is
  /// open.
  bool pop(_InlineHtmlStyleTag tag) {
    final List<_InlineHtmlStyleLevel> open = _open[tag.index];
    if (open.isEmpty) {
      return false;
    }
    final _InlineHtmlStyleLevel level = open.removeLast()..open = false;
    if (level.style != null) {
      final _InlineHtmlStyleLevel? below = level.below;
      final _InlineHtmlStyleLevel? above = level.above;
      _unlink(level);
      _rebuild(below, above);
    }
    return true;
  }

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
  bool? _cachedSoftBreakAsHardBreak;
  Object? _cachedSelectionToken;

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
    final List<InlineSpan>? trailingSpans = widget.trailingSpans;
    final bool hasTrailingSpans =
        trailingSpans != null && trailingSpans.isNotEmpty;

    final Widget? cached = _cachedRichText;
    if (!hasTrailingSpans &&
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
        widget.softBreakAsHardBreak == _cachedSoftBreakAsHardBreak &&
        identical(widget.selectionToken, _cachedSelectionToken)) {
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
    final _InlineBuildAccumulator acc = _InlineBuildAccumulator(env);
    final TextStyle effectiveStyle = env.resolveTextStyle(widget.baseStyle);

    final List<InlineSpan> spans = _buildInlines(
      context,
      widget.nodes,
      effectiveStyle,
      linkRecognizer: null,
      isLink: false,
      recognizerPool: pool,
      nextRecognizers: nextRecognizers,
      acc: acc,
    );
    acc.finish();
    final List<InlineSpan> effectiveSpans;
    if (hasTrailingSpans) {
      effectiveSpans = List<InlineSpan>.of(spans)..addAll(trailingSpans);
      if (trailingSpans.any((InlineSpan span) => span is WidgetSpan)) {
        acc.hasWidgetSpan = true;
      }
    } else {
      effectiveSpans = spans;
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
    final Widget built;
    if (!acc.hasWidgetSpan) {
      final TextSpan rootSpan = env.applySpacingOverrides(baseSpan);
      built = FastMarkdownText(
        span: rootSpan,
        plainText: rootSpan.toPlainText(includeSemanticsLabels: false),
        effectiveStyle: effectiveStyle,
        resolvedTextAlign: widget.textAlign,
        resolvedTextDirection: env.textDirection,
        resolvedTextScaler: env.textScaler,
        resolvedLocale: env.locale,
        selectionRegistrar: env.selectionRegistrar,
        selectionColor: env.selectionColor,
        selectionMouseCursor: env.selectionMouseCursor,
        useLeafRenderBox: nextRecognizers.isEmpty,
        selectionToken: widget.selectionToken,
      );
    } else {
      built = MarkdownRichText.rich(
        baseSpan,
        textAlign: widget.textAlign,
        textDirection: env.textDirection,
        textScaler: env.textScaler,
        locale: env.locale,
        selectionColor: env.selectionColor,
      );
    }
    _cachedRichText = hasTrailingSpans ? null : built;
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
    _cachedSoftBreakAsHardBreak = widget.softBreakAsHardBreak;
    _cachedSelectionToken = widget.selectionToken;
    return built;
  }

  TapGestureRecognizer _acquireRecognizer(
    String key,
    VoidCallback onTap,
    Map<String, List<TapGestureRecognizer>>? pool,
    List<_TrackedRecognizer> nextRecognizers,
  ) {
    final List<TapGestureRecognizer>? bucket = pool?[key];
    final TapGestureRecognizer recognizer =
        (bucket != null && bucket.isNotEmpty)
        ? bucket.removeAt(0)
        : TapGestureRecognizer();
    recognizer.onTap = onTap;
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
    Map<int, int>? rawPairCloseByOpen,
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
    if (start >= limit) {
      return const <InlineSpan>[];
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
        final _RawHtmlDirective directive = _parseRawHtmlDirective(
          node.html,
          resolveHtml: widget.resolveHtml,
        );
        switch (directive.kind) {
          case _RawHtmlDirectiveKind.openUnderline:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.underline);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeUnderline:
            tagStack?.pop(_InlineHtmlStyleTag.underline);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openStrikethrough:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.strikethrough);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeStrikethrough:
            tagStack?.pop(_InlineHtmlStyleTag.strikethrough);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openStrong:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.strong);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeStrong:
            tagStack?.pop(_InlineHtmlStyleTag.strong);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openEmphasis:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.emphasis);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeEmphasis:
            tagStack?.pop(_InlineHtmlStyleTag.emphasis);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openCite:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.cite);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeCite:
            tagStack?.pop(_InlineHtmlStyleTag.cite);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openDfn:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.dfn);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeDfn:
            tagStack?.pop(_InlineHtmlStyleTag.dfn);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openSmall:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.small);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeSmall:
            tagStack?.pop(_InlineHtmlStyleTag.small);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openQuote:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.quote);
            result.add(
              TextSpan(
                text: '\u201C',
                style: _applyLinkUnderline(activeStyle, underlineLinkText),
                recognizer: linkRecognizer,
                mouseCursor: linkCursor,
              ),
            );
            acc.recordVisibleAtom();
          case _RawHtmlDirectiveKind.closeQuote:
            if (tagStack?.pop(_InlineHtmlStyleTag.quote) ?? false) {
              result.add(
                TextSpan(
                  text: '\u201D',
                  style: _applyLinkUnderline(activeStyle, underlineLinkText),
                  recognizer: linkRecognizer,
                  mouseCursor: linkCursor,
                ),
              );
              acc.recordVisibleAtom();
            } else {
              acc.recordDroppedRawHtml();
            }
          case _RawHtmlDirectiveKind.openCode:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.code);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeCode:
            tagStack?.pop(_InlineHtmlStyleTag.code);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openSamp:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.samp);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeSamp:
            tagStack?.pop(_InlineHtmlStyleTag.samp);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openVar:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.variable);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeVar:
            tagStack?.pop(_InlineHtmlStyleTag.variable);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openHighlight:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.highlight);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.closeHighlight:
            tagStack?.pop(_InlineHtmlStyleTag.highlight);
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openSubscript:
          case _RawHtmlDirectiveKind.openSuperscript:
            if (inlineHtmlDepth >= _maxInlineHtmlDepth) {
              acc.recordDroppedRawHtml();
              break;
            }
            rawPairCloseByOpen ??= _computeRawHtmlPairCloses(
              nodes,
              start,
              limit,
              resolveHtml: widget.resolveHtml,
            );
            final int? closeIndex = rawPairCloseByOpen[i];
            if (closeIndex != null && closeIndex < limit) {
              if (i + 1 < closeIndex) {
                final bool isSuperscript =
                    directive.kind == _RawHtmlDirectiveKind.openSuperscript;
                result.add(
                  _buildScriptSpan(
                    context,
                    nodes,
                    activeStyle,
                    start: i + 1,
                    end: closeIndex,
                    rawPairCloseByOpen: rawPairCloseByOpen,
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
              } else {
                acc.recordDroppedRawHtml();
              }
              i = closeIndex;
            } else {
              acc.recordDroppedRawHtml();
            }
          case _RawHtmlDirectiveKind.closeSubscript:
          case _RawHtmlDirectiveKind.closeSuperscript:
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.openAbbr:
            if (inlineHtmlDepth >= _maxInlineHtmlDepth) {
              acc.recordDroppedRawHtml();
              break;
            }
            rawPairCloseByOpen ??= _computeRawHtmlPairCloses(
              nodes,
              start,
              limit,
              resolveHtml: widget.resolveHtml,
            );
            final int? closeIndex = rawPairCloseByOpen[i];
            if (closeIndex != null && closeIndex < limit) {
              if (i + 1 < closeIndex) {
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
                      rawPairCloseByOpen: rawPairCloseByOpen,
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
                  acc.recordDroppedRawHtml();
                  result.addAll(
                    _buildInlines(
                      context,
                      nodes,
                      activeStyle,
                      start: i + 1,
                      end: closeIndex,
                      rawPairCloseByOpen: rawPairCloseByOpen,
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
                  acc.recordDroppedRawHtml();
                }
              } else {
                acc.recordDroppedRawHtml();
              }
              i = closeIndex;
            } else {
              acc.recordDroppedRawHtml();
            }
          case _RawHtmlDirectiveKind.closeAbbr:
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.anchor:
            final String? anchorId = directive.value;
            if (anchorId != null && anchorId.isNotEmpty) {
              acc.hasWidgetSpan = true;
              result.add(
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: ExcludeSemantics(
                    child: MarkdownAnchorTarget(
                      slugs: <String>[anchorId],
                      controller: widget.controller,
                      child: const SizedBox.shrink(),
                    ),
                  ),
                ),
              );
            }
            acc.recordDroppedRawHtml();
          case _RawHtmlDirectiveKind.none:
            acc.recordDroppedRawHtml();
        }
        continue;
      }

      result.add(
        _buildInline(
          context,
          node,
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
    return result;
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
        final double baseSize = current.fontSize ?? widget.theme.fontSize;
        return current.copyWith(
          fontFamily: widget.theme.effectiveCodeFontFamily,
          fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
          fontSize: baseSize * widget.theme.chromeMetrics.inlineCodeFontScale,
          color: isLink
              ? current.color
              : widget.theme.resolveInlineCodeForeground(current.color),
          backgroundColor: widget.theme.effectiveInlineCodeBackground,
        );
      case _InlineHtmlStyleTag.highlight:
        return widget.theme.resolveHighlightStyle(current);
    }
  }

  InlineSpan _buildInline(
    BuildContext context,
    MarkdownInlineNode node,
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
    final MarkdownThemeData theme = widget.theme;
    final MarkdownBuilderDelegates delegates = widget.delegates;
    final MouseCursor? linkCursor = linkRecognizer != null
        ? SystemMouseCursors.click
        : null;

    InlineSpan buildDecoratedChildSpan(
      List<MarkdownInlineNode> children,
      TextStyle childStyle,
    ) {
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
        final String text = (acc.afterLineBreak || acc.spaceBeforeDroppedHtml)
            ? _stripLeadingAsciiSpaceOrTab(node.text)
            : node.text;
        if (text.isEmpty) {
          return const TextSpan();
        }
        acc.recordText(text);
        return TextSpan(
          text: text,
          style: _applyLinkUnderline(style, underlineLinkText),
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
      case SoftBreakNode():
        if (widget.softBreakAsHardBreak) {
          acc.recordLineBreak();
          return TextSpan(text: '\n', style: style);
        }
        if (acc.afterLineBreak || acc.spaceBeforeDroppedHtml) {
          return const TextSpan();
        }
        acc.trailingAsciiWs = true;
        return TextSpan(
          text: ' ',
          style: _applyLinkUnderline(style, underlineLinkText),
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
      case HardBreakNode():
      case InlineBreakNode():
        acc.recordLineBreak();
        return TextSpan(text: '\n', style: style);
      case CodeSpanNode():
        acc.recordVisibleAtom(bidiText: node.literal);
        final double baseSize = style.fontSize ?? theme.fontSize;
        final TextStyle codeStyle = _applyLinkUnderline(
          style.copyWith(
            fontFamily: theme.effectiveCodeFontFamily,
            fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
            fontSize: baseSize * theme.chromeMetrics.inlineCodeFontScale,
            color: linkRecognizer != null
                ? style.color
                : theme.resolveInlineCodeForeground(style.color),
            backgroundColor: theme.effectiveInlineCodeBackground,
          ),
          underlineLinkText,
        );
        return TextSpan(
          text: node.literal,
          style: codeStyle,
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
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
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case ImageNode():
        acc.hasWidgetSpan = true;
        return _flankVisibleWidgetSpan(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            style: const TextStyle(decoration: TextDecoration.none),
            child: _buildInlineImage(context, node, isLink: isLink),
          ),
          acc,
        );
      case PictureInlineNode():
        acc.hasWidgetSpan = true;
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
        return _flankVisibleWidgetSpan(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            style: const TextStyle(decoration: TextDecoration.none),
            child: _buildInlineImage(context, syntheticImage, isLink: isLink),
          ),
          acc,
        );
      case MathInlineNode():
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
            return _flankVisibleWidgetSpan(custom, acc);
          }
          acc.recordVisibleAtom(bidiText: node.latex);
          return custom;
        }
        acc.hasWidgetSpan = true;
        if (delegates.enableBuiltInMath) {
          final Widget builtInMath = buildBuiltInInlineMathWidget(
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
              child: _wrapAtomInLink(builtInMath, isLink: isLink),
            ),
            acc,
          );
        }
        final double baseSize = style.fontSize ?? theme.fontSize;
        final MarkdownChromeMetrics chrome = theme.chromeMetrics;
        final Widget mathChip = Semantics(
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
              color: theme.codeBackground,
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
            child: _wrapAtomInLink(mathChip, isLink: isLink),
          ),
          acc,
        );
      case FootnoteRefNode():
        acc.hasWidgetSpan = true;
        return _flankEuropeanNumberSpan(
          _buildFootnoteRefSpan(node, style),
          acc,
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
        if (kbdDepth >= _maxVisualKbdBoxDepth) {
          return TextSpan(
            style: kbdStyle,
            children: _buildInlines(
              context,
              node.children,
              kbdStyle,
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
        );
        final List<InlineSpan> kbdChildren = _buildInlines(
          context,
          node.children,
          kbdStyle,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth + 1,
          linkRecognizer: null,
          isLink: false,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: childAcc,
        );
        childAcc.finish();
        acc.recordAtomContent(childAcc);
        final Widget keycap = Semantics(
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
                top: BorderSide(
                  color: theme.border,
                  width: chrome.kbdBorderWidth,
                ),
                left: BorderSide(
                  color: theme.border,
                  width: chrome.kbdBorderWidth,
                ),
                right: BorderSide(
                  color: theme.border,
                  width: chrome.kbdBorderWidth,
                ),
                bottom: BorderSide(
                  color: theme.border,
                  width: chrome.kbdBottomBorderWidth,
                ),
              ),
            ),
            child: MarkdownRichText.rich(
              TextSpan(style: kbdStyle, children: kbdChildren),
            ),
          ),
        );
        return _flankVisibleWidgetSpan(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _wrapAtomInLink(keycap, isLink: isLink),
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
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case AnchorInlineNode():
        acc.hasWidgetSpan = true;
        final bool hasExplicitId = rawAnchorHasExplicitId(node);
        final List<String> slugs = <String>[
          if (hasExplicitId && node.id.isNotEmpty) node.id,
          if (node.name != null &&
              node.name!.isNotEmpty &&
              (!hasExplicitId || node.name != node.id))
            node.name!,
        ];
        final WidgetSpan anchorSpan = WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: ExcludeSemantics(
            child: MarkdownAnchorTarget(
              slugs: slugs,
              controller: widget.controller,
              child: const SizedBox.shrink(),
            ),
          ),
        );
        acc.recordDroppedRawHtml();
        if (node.children.isEmpty) {
          return anchorSpan;
        }
        return TextSpan(
          style: style,
          children: <InlineSpan>[
            anchorSpan,
            ..._buildInlines(
              context,
              node.children,
              style,
              inlineHtmlDepth: inlineHtmlDepth,
              kbdDepth: kbdDepth,
              linkRecognizer: linkRecognizer,
              isLink: isLink,
              underlineLinkText: underlineLinkText,
              recognizerPool: recognizerPool,
              nextRecognizers: nextRecognizers,
              acc: acc,
            ),
          ],
        );
      case RawHtmlInlineNode():
        acc.recordDroppedRawHtml();
        return const TextSpan();
    }
  }

  InlineSpan _buildScriptSpan(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    TextStyle style, {
    int start = 0,
    int? end,
    Map<int, int>? rawPairCloseByOpen,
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
    if (inlineHtmlDepth >= _maxInlineHtmlDepth) {
      return TextSpan(
        style: style,
        children: _buildInlines(
          context,
          nodes,
          style,
          start: start,
          end: end,
          rawPairCloseByOpen: rawPairCloseByOpen,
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
    acc.hasWidgetSpan = true;
    final double baseSize = style.fontSize ?? widget.theme.fontSize;
    final MarkdownChromeMetrics chrome = widget.theme.chromeMetrics;
    final TextStyle scriptStyle = style.copyWith(
      fontSize: baseSize * chrome.scriptFontScale,
      height: 1.0,
    );
    final int controlsBefore = _controlsBuilt;
    final _InlineBuildAccumulator childAcc = _InlineBuildAccumulator(acc.env);
    final List<InlineSpan> childSpans = _buildInlines(
      context,
      nodes,
      scriptStyle,
      start: start,
      end: end,
      rawPairCloseByOpen: rawPairCloseByOpen,
      inlineHtmlDepth: inlineHtmlDepth + 1,
      kbdDepth: kbdDepth,
      linkRecognizer: null,
      isLink: false,
      underlineLinkText: underlineLinkText,
      recognizerPool: recognizerPool,
      nextRecognizers: nextRecognizers,
      acc: childAcc,
    );
    childAcc.finish();
    acc.recordAtomContent(childAcc);
    final double dy = isSuperscript
        ? -baseSize * chrome.superscriptOffsetFactor
        : baseSize * chrome.subscriptOffsetFactor;
    final Widget scriptWidget = Transform.translate(
      offset: Offset(0.0, dy),
      child: MarkdownRichText.rich(
        TextSpan(style: scriptStyle, children: childSpans),
      ),
    );
    if (!isLink) {
      return _flankVisibleWidgetSpan(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: scriptWidget,
        ),
        acc,
      );
    }
    assert(_enclosingLink != null);
    // A script that built a control keeps that control's own node: merging
    // would fold the control into the link's node and take its activation.
    final _LinkNodeMode mode = _controlsBuilt != controlsBefore
        ? _LinkNodeMode.container
        : _LinkNodeMode.merged;
    return _flankVisibleWidgetSpan(
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: _InlineLink(
          link: _enclosingLink!,
          content: (BuildContext _, FocusNode? _) =>
              (child: scriptWidget, mode: mode),
        ),
      ),
      acc,
    );
  }

  InlineSpan _buildAbbrSpan(
    BuildContext context,
    List<MarkdownInlineNode> nodes,
    TextStyle style, {
    AbbrInlineNode? node,
    required String title,
    int start = 0,
    int? end,
    Map<int, int>? rawPairCloseByOpen,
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
    if (inlineHtmlDepth >= _maxInlineHtmlDepth) {
      return TextSpan(
        style: abbrStyle,
        children: _buildInlines(
          context,
          nodes,
          abbrStyle,
          start: start,
          end: limit,
          rawPairCloseByOpen: rawPairCloseByOpen,
          inlineHtmlDepth: inlineHtmlDepth,
          kbdDepth: kbdDepth,
          linkRecognizer: linkRecognizer,
          isLink: isLink,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        ),
      );
    }
    acc.hasWidgetSpan = true;
    final _InlineBuildAccumulator childAcc = _InlineBuildAccumulator(acc.env);
    final List<InlineSpan> abbrChildren = _buildInlines(
      context,
      nodes,
      abbrStyle,
      start: start,
      end: limit,
      rawPairCloseByOpen: rawPairCloseByOpen,
      inlineHtmlDepth: inlineHtmlDepth + 1,
      kbdDepth: kbdDepth,
      linkRecognizer: null,
      isLink: false,
      recognizerPool: recognizerPool,
      nextRecognizers: nextRecognizers,
      acc: childAcc,
    );
    childAcc.finish();
    acc.recordAtomContent(childAcc);
    Widget labelWidget = MarkdownRichText.rich(
      TextSpan(style: abbrStyle, children: abbrChildren),
    );
    final MarkdownAbbrBuilder? builder = widget.delegates.abbrBuilder;
    if (builder != null) {
      labelWidget = builder(
        context,
        node ??
            AbbrInlineNode(
              title: title,
              children: nodes.sublist(start, limit),
              span: nodes[start - 1].span,
            ),
        labelWidget,
      );
    } else if (acc.env.hasOverlay) {
      labelWidget = Tooltip(
        message: title,
        excludeFromSemantics: true,
        child: labelWidget,
      );
    }
    final Widget semanticAbbr = Semantics(
      label: _inlinesSliceToPlainText(nodes, start, limit),
      tooltip: title,
      excludeSemantics: true,
      child: labelWidget,
    );
    return _flankVisibleWidgetSpan(
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: _wrapAtomInLink(semanticAbbr, isLink: isLink),
      ),
      acc,
    );
  }

  /// The live link whose children are being built, or `null` outside one.
  ///
  /// It is the one carrier of the link for everything built inside it: the
  /// widgets that wrap themselves in the link read its action and address,
  /// and an image reads it at any depth, inside a `<sub>` or `<sup>` too.
  _EnclosingLink? _enclosingLink;

  /// How many controls with a semantics node of their own (footnote
  /// references, and the engine's held-back cards inside a link, as
  /// [_drawsHeldBackCard] decides) this build has made.
  ///
  /// A linked `<sub>` or `<sup>` reads it before and after its children to
  /// learn whether merging them into the link's node would swallow a control.
  int _controlsBuilt = 0;

  InlineSpan _buildLinkSpan(
    BuildContext context,
    LinkNode node,
    TextStyle style, {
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
    if (widget.resolveHtml && widget.controller != null) {
      final String? anchorId = rawLinkAnchorId(node);
      final String? anchorName = rawLinkAnchorName(node);
      if ((anchorId != null && anchorId.isNotEmpty) ||
          (anchorName != null && anchorName.isNotEmpty)) {
        final List<String> anchorSlugs = <String>[
          if (anchorId != null && anchorId.isNotEmpty) anchorId,
          if (anchorName != null &&
              anchorName.isNotEmpty &&
              anchorName != anchorId)
            anchorName,
        ];
        acc.hasWidgetSpan = true;
        anchorSpan = WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: ExcludeSemantics(
            child: MarkdownAnchorTarget(
              slugs: anchorSlugs,
              controller: widget.controller,
              child: const SizedBox.shrink(),
            ),
          ),
        );
      }
    }

    if (!isAllowed) {
      final List<InlineSpan> blockedChildren = _buildInlines(
        context,
        node.children,
        style,
        inlineHtmlDepth: inlineHtmlDepth,
        kbdDepth: kbdDepth,
        linkRecognizer: null,
        isLink: false,
        recognizerPool: recognizerPool,
        nextRecognizers: nextRecognizers,
        acc: acc,
      );
      return TextSpan(
        style: style,
        children: anchorSpan == null
            ? blockedChildren
            : <InlineSpan>[anchorSpan, ...blockedChildren],
      );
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
      final String recognizerKey = '$destination\u0000${node.title ?? ''}';
      recognizer = _acquireRecognizer(
        recognizerKey,
        onTap,
        recognizerPool,
        nextRecognizers,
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
    _enclosingLink = _EnclosingLink(
      node: node,
      destination: destination,
      url: parsedUri,
      onTap: onTap,
    );
    final List<InlineSpan> linkChildren;
    try {
      linkChildren = _buildInlines(
        context,
        node.children,
        linkStyle,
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
    return TextSpan(
      style: linkStyle,
      children: anchorSpan == null
          ? linkChildren
          : <InlineSpan>[anchorSpan, ...linkChildren],
    );
  }

  WidgetSpan _buildFootnoteRefSpan(FootnoteRefNode node, TextStyle style) {
    _controlsBuilt++;
    final MarkdownThemeData theme = widget.theme;
    final double baseSize = style.fontSize ?? theme.fontSize;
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

    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final Widget badge = MarkdownAnchorTarget(
      slugs: <String>[refAnchorId],
      controller: widget.controller,
      child: MarkdownInteractiveAction(
        onActivate: handleTap,
        semanticLabel: 'Footnote ${node.index}',
        focusBorderColor: theme.accent,
        focusBorderRadius: chrome.focusBorderRadius,
        focusBorderWidth: chrome.focusBorderWidth,
        child: Transform.translate(
          offset: Offset(0.0, -baseSize * chrome.footnoteRefOffsetFactor),
          child: MarkdownRichText(
            '[${node.index}]',
            style: style.copyWith(
              color: theme.effectiveLinkColor,
              fontSize: baseSize * chrome.footnoteRefFontScale,
              fontWeight: FontWeight.w600,
              height: 1.0,
            ),
          ),
        ),
      ),
    );

    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: badge,
    );
  }

  /// Wraps [atom], an inline widget with no control of its own, in the
  /// enclosing link when it is the outermost widget of a live link.
  Widget _wrapAtomInLink(Widget atom, {required bool isLink}) {
    if (!isLink) {
      return atom;
    }
    assert(_enclosingLink != null);
    return _InlineLink(
      link: _enclosingLink!,
      content: (BuildContext _, FocusNode? _) =>
          (child: atom, mode: _LinkNodeMode.merged),
    );
  }

  /// Builds the inline image [node]: wrapped in the enclosing link when it is
  /// the outermost widget of a live link, else the image alone.
  ///
  /// An image inside a link without being its outermost widget (inside a
  /// `<sub>` or `<sup>` in the link) counts as a control when the engine
  /// draws its held-back card there, by the rule a linked image decides its
  /// link's node by ([_drawsHeldBackCard]).
  Widget _buildInlineImage(
    BuildContext context,
    ImageNode node, {
    required bool isLink,
  }) {
    final _EnclosingLink? link = _enclosingLink;
    if (isLink) {
      assert(link != null);
      return _buildLinkedImageWidget(
        node: node,
        link: link!,
        theme: widget.theme,
        delegates: widget.delegates,
        urlPolicy: widget.urlPolicy,
        remoteImagesApproved: widget.remoteImagesApproved,
        onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
      );
    }
    if (link == null) {
      return buildMarkdownImageWidget(
        context: context,
        node: node,
        theme: widget.theme,
        delegates: widget.delegates,
        urlPolicy: widget.urlPolicy,
        remoteImagesApproved: widget.remoteImagesApproved,
        onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
      );
    }
    final _LinkedImage image = _requestLinkedImage(
      context,
      node,
      link,
      delegates: widget.delegates,
      urlPolicy: widget.urlPolicy,
      remoteImagesApproved: widget.remoteImagesApproved,
    );
    if (_drawsHeldBackCard(image)) {
      _controlsBuilt++;
    }
    return _drawLinkedImage(
      context: context,
      node: node,
      link: link,
      image: image,
      theme: widget.theme,
      delegates: widget.delegates,
      onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
    );
  }
}

/// Builds a security-gated image widget respecting [MarkdownUrlPolicy],
/// [MarkdownImagePolicy], and optional [MarkdownBuilderDelegates.imageBuilder],
/// for an image outside any live link.
Widget buildMarkdownImageWidget({
  required BuildContext context,
  required ImageNode node,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  VoidCallback? onRequestLoadRemoteImages,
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
    return _drawImage(
      context: context,
      node: node,
      theme: theme,
      delegates: delegates,
      destination: destination,
      isRemote: isRemote,
      refusal: refusal,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
    );
  }
  final MarkdownImageRequest request = MarkdownImageRequest(
    node: node,
    destination: destination,
    linkDestination: null,
    refusal: refusal,
  );
  return Builder(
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
      ),
    ),
  );
}

/// Whether the engine draws its held-back card, with its Load remote images
/// button, for a linked [image]: the image waits for approval and no request
/// builder replaced the card.
///
/// It is the one rule by which a link's node keeps that button's own node:
/// the card as a link's outermost widget stands beside the link
/// ([_LinkNodeMode.siblings]), and the card inside a linked `<sub>` or
/// `<sup>` makes the script's link a container ([_LinkNodeMode.container]).
bool _drawsHeldBackCard(_LinkedImage image) =>
    image.custom == null &&
    image.refusal == MarkdownImageRefusal.remoteNeedsApproval;

/// The widget for a linked [image]: the request builder's, else the
/// engine's own drawing inside [link].
Widget _drawLinkedImage({
  required BuildContext context,
  required ImageNode node,
  required _EnclosingLink link,
  required _LinkedImage image,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  VoidCallback? onRequestLoadRemoteImages,
  _SiblingLink? siblingLink,
}) =>
    image.custom ??
    _drawImage(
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

/// Builds the inline image [node] as the outermost widget of the live [link]:
/// one [_InlineLink] whose content is the image.
///
/// The engine's held-back card stands beside the link's node
/// ([_LinkNodeMode.siblings]), so its Load button keeps a node of its own;
/// everything else, a builder's widget included, is part of the link's node.
Widget _buildLinkedImageWidget({
  required ImageNode node,
  required _EnclosingLink link,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  VoidCallback? onRequestLoadRemoteImages,
}) {
  return _InlineLink(
    link: link,
    content: (BuildContext context, FocusNode? focusNode) {
      final _LinkedImage image = _requestLinkedImage(
        context,
        node,
        link,
        delegates: delegates,
        urlPolicy: urlPolicy,
        remoteImagesApproved: remoteImagesApproved,
      );
      final bool heldBack = _drawsHeldBackCard(image);
      return (
        child: _drawLinkedImage(
          context: context,
          node: node,
          link: link,
          image: image,
          theme: theme,
          delegates: delegates,
          onRequestLoadRemoteImages: onRequestLoadRemoteImages,
          siblingLink: heldBack ? (link: link, focusNode: focusNode) : null,
        ),
        mode: heldBack ? _LinkNodeMode.siblings : _LinkNodeMode.merged,
      );
    },
  );
}

/// The one judgement of an image's destination: [ImageNode.destination]
/// stripped of control characters and whitespace, whether it is remote, and
/// why the engine would not draw it (`null` when it would).
({String destination, bool isRemote, MarkdownImageRefusal? refusal})
_resolveImage(
  ImageNode node, {
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
}) {
  final String destination = stripUrlControlAndWhitespace(node.destination);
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
/// link. [siblingLink] is set only for the held-back card that is the link's
/// outermost widget, which then carries the link itself.
Widget _drawImage({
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
      return _ImagePlaceholderCard(
        theme: theme,
        title: node.alt.isNotEmpty ? node.alt : 'Image blocked',
        subtitle: 'Disallowed URL scheme',
        allowLoadAction: false,
      );
    case MarkdownImageRefusal.remoteBlocked:
      return _ImagePlaceholderCard(
        theme: theme,
        title: node.alt.isNotEmpty ? node.alt : 'Remote image blocked',
        subtitle: _displayHostOrPath(destination),
        allowLoadAction: false,
      );
    case MarkdownImageRefusal.remoteNeedsApproval:
      return _ImagePlaceholderCard(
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
      );
    case null:
      break;
  }

  final MarkdownImageBuilder? customBuilder = delegates.imageBuilder;
  if (customBuilder != null) {
    return Builder(
      builder: (BuildContext scopedContext) =>
          customBuilder(scopedContext, node),
    );
  }

  final double? fraction = markdownPercentFraction(node.widthText);
  final double? explicitWidth = imagePixelWidth(fraction, node);
  final double? explicitHeight = imagePixelHeight(fraction, node);
  final String? semanticLabel = link != null || node.alt.isEmpty
      ? null
      : node.alt;
  // The label goes on the frame, not around the Image: errorBuilder's card
  // is returned without the frame builder and names itself.
  final ImageFrameBuilder? linkedFrame = link == null
      ? null
      : _linkedImageFrame(_linkedImageName(node, link));

  if (destination.toLowerCase().startsWith('data:image/')) {
    final Uint8List? bytes = _decodeSafeDataImage(destination);
    if (bytes != null) {
      final Image image = Image.memory(
        bytes,
        width: explicitWidth,
        height: explicitHeight,
        fit: BoxFit.contain,
        semanticLabel: semanticLabel,
        excludeFromSemantics: link != null,
        frameBuilder: linkedFrame,
        errorBuilder:
            (BuildContext ctx, Object error, StackTrace? stackTrace) =>
                _ImagePlaceholderCard(
                  theme: theme,
                  title: node.alt.isNotEmpty ? node.alt : 'Invalid image data',
                  subtitle: 'Unable to decode inline image',
                  allowLoadAction: false,
                ),
      );
      return percentSizedImage(fraction, node, image);
    }
  }

  if (isRemote) {
    final String normalizedUrl = destination.startsWith('//')
        ? 'https:$destination'
        : destination;
    final Image image = Image.network(
      normalizedUrl,
      width: explicitWidth,
      height: explicitHeight,
      fit: BoxFit.contain,
      semanticLabel: semanticLabel,
      excludeFromSemantics: link != null,
      frameBuilder: linkedFrame,
      errorBuilder: (BuildContext ctx, Object error, StackTrace? stackTrace) =>
          _ImagePlaceholderCard(
            theme: theme,
            title: node.alt.isNotEmpty ? node.alt : 'Image unavailable',
            subtitle: _displayHostOrPath(normalizedUrl),
            allowLoadAction: false,
          ),
    );
    return percentSizedImage(fraction, node, image);
  }

  return _ImagePlaceholderCard(
    theme: theme,
    title: node.alt.isNotEmpty ? node.alt : 'Local image',
    subtitle: destination,
    allowLoadAction: false,
  );
}

/// The name of the engine's decoded image inside [link]: its alt, else the
/// link's own text, else the image's title, else the link's title, else the
/// link's destination as written.
///
/// It follows how a browser names a link from its content: an image with an
/// empty alt adds nothing to a link that has words, falls back to its title
/// in a link that has none, then the link to its own title, and a screen
/// reader speaks the address of a link with no name at all. The link's text
/// is [_EnclosingLink.text], built once for the link; this image's empty alt
/// adds nothing to it.
String _linkedImageName(ImageNode node, _EnclosingLink link) {
  if (node.alt.isNotEmpty) {
    return node.alt;
  }
  final String linkText = link.text;
  if (linkText.isNotEmpty) {
    return linkText;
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
    return SelectionContainer.disabled(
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
            border: Border.all(
              color: theme.border,
              width: chrome.cardBorderWidth,
            ),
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
                            chrome.imagePlaceholderActionPaddingVertical == 5.0
                        ? const EdgeInsets.symmetric(
                            horizontal: 10.0,
                            vertical: 5.0,
                          )
                        : EdgeInsets.symmetric(
                            horizontal:
                                chrome.imagePlaceholderActionPaddingHorizontal,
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

enum _RawHtmlDirectiveKind {
  none,
  openUnderline,
  closeUnderline,
  openStrikethrough,
  closeStrikethrough,
  openStrong,
  closeStrong,
  openEmphasis,
  closeEmphasis,
  openCite,
  closeCite,
  openDfn,
  closeDfn,
  openSmall,
  closeSmall,
  openQuote,
  closeQuote,
  openCode,
  closeCode,
  openSamp,
  closeSamp,
  openVar,
  closeVar,
  openHighlight,
  closeHighlight,
  openSubscript,
  closeSubscript,
  openSuperscript,
  closeSuperscript,
  openAbbr,
  closeAbbr,
  anchor,
}

final class _RawHtmlDirective {
  const _RawHtmlDirective(this.kind, [this.value]);

  final _RawHtmlDirectiveKind kind;
  final String? value;

  static const _RawHtmlDirective none = _RawHtmlDirective(
    _RawHtmlDirectiveKind.none,
  );
}

final RegExp _rawAnchorAttrPattern = RegExp(
  r'''^<a\b[^>]*\b(?:id|name)\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>$''',
  caseSensitive: false,
);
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

const int _maxInlineHtmlDepth = 32;

Map<int, int> _computeRawHtmlPairCloses(
  List<MarkdownInlineNode> nodes,
  int start,
  int limit, {
  bool resolveHtml = false,
}) {
  final Map<int, int> closeByOpen = <int, int>{};
  final List<int> subStack = <int>[];
  final List<int> supStack = <int>[];
  final List<int> abbrStack = <int>[];

  for (int i = start; i < limit; i++) {
    final MarkdownInlineNode candidate = nodes[i];
    if (candidate is! RawHtmlInlineNode) {
      continue;
    }
    switch (_parseRawHtmlDirective(
      candidate.html,
      resolveHtml: resolveHtml,
    ).kind) {
      case _RawHtmlDirectiveKind.openSubscript:
        subStack.add(i);
      case _RawHtmlDirectiveKind.closeSubscript:
        if (subStack.isNotEmpty) {
          closeByOpen[subStack.removeLast()] = i;
        }
      case _RawHtmlDirectiveKind.openSuperscript:
        supStack.add(i);
      case _RawHtmlDirectiveKind.closeSuperscript:
        if (supStack.isNotEmpty) {
          closeByOpen[supStack.removeLast()] = i;
        }
      case _RawHtmlDirectiveKind.openAbbr:
        abbrStack.add(i);
      case _RawHtmlDirectiveKind.closeAbbr:
        if (abbrStack.isNotEmpty) {
          closeByOpen[abbrStack.removeLast()] = i;
        }
      default:
        break;
    }
  }
  return closeByOpen;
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

_RawHtmlDirective _parseAbbrOpenDirective(
  String rawHtml,
  int start,
  int end,
  HtmlTokenProfile profile,
) {
  int i = start;
  String? title;
  bool selfClosing = false;

  while (i < end) {
    while (i < end && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
      i++;
    }
    if (i >= end) {
      break;
    }
    final int cu = rawHtml.codeUnitAt(i);
    if (cu == 0x2F) {
      if (i == end - 1) {
        selfClosing = true;
      }
      i++;
      continue;
    }
    final int attrNameStart = i;
    while (i < end) {
      final int c = rawHtml.codeUnitAt(i);
      if (isHtmlAsciiWhitespace(c) || c == 0x3D || c == 0x2F) {
        break;
      }
      i++;
    }
    if (i == attrNameStart) {
      i++;
      continue;
    }
    final String attrName = rawHtml.substring(attrNameStart, i).toLowerCase();
    while (i < end && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
      i++;
    }
    String rawVal = '';
    if (i < end && rawHtml.codeUnitAt(i) == 0x3D) {
      i++;
      while (i < end && isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
        i++;
      }
      if (i < end) {
        final int q = rawHtml.codeUnitAt(i);
        if (q == 0x22 || q == 0x27) {
          i++;
          final int valStart = i;
          while (i < end && rawHtml.codeUnitAt(i) != q) {
            i++;
          }
          rawVal = rawHtml.substring(valStart, i);
          if (i < end && rawHtml.codeUnitAt(i) == q) {
            i++;
          }
        } else {
          final int valStart = i;
          while (i < end && !isHtmlAsciiWhitespace(rawHtml.codeUnitAt(i))) {
            i++;
          }
          if (i == end && i > valStart && rawHtml.codeUnitAt(i - 1) == 0x2F) {
            rawVal = rawHtml.substring(valStart, i - 1);
            selfClosing = true;
          } else {
            rawVal = rawHtml.substring(valStart, i);
          }
        }
      }
    }
    if (attrName == 'title' && title == null) {
      title = decodeRawHtmlEntities(rawVal, profile, attribute: true).trim();
    }
  }

  if (selfClosing) {
    return _RawHtmlDirective.none;
  }
  return _RawHtmlDirective(_RawHtmlDirectiveKind.openAbbr, title);
}

_RawHtmlDirective _parseRawHtmlDirective(
  String rawHtml, {
  bool resolveHtml = false,
}) {
  final int len = rawHtml.length;
  if (len < 3 ||
      rawHtml.codeUnitAt(0) != 0x3C ||
      rawHtml.codeUnitAt(len - 1) != 0x3E) {
    return _RawHtmlDirective.none;
  }
  final bool isClosing = rawHtml.codeUnitAt(1) == 0x2F;
  final int nameStart = isClosing ? 2 : 1;
  int pos = nameStart;
  while (pos < len - 1) {
    final int cu = rawHtml.codeUnitAt(pos);
    if ((cu >= 0x41 && cu <= 0x5A) ||
        (cu >= 0x61 && cu <= 0x7A) ||
        (cu >= 0x30 && cu <= 0x39)) {
      pos++;
    } else {
      break;
    }
  }
  if (pos == nameStart) {
    return _RawHtmlDirective.none;
  }
  if (pos < len - 1) {
    final int afterCu = rawHtml.codeUnitAt(pos);
    if (!isHtmlAsciiWhitespace(afterCu) && (isClosing || afterCu != 0x2F)) {
      return _RawHtmlDirective.none;
    }
    if (isClosing) {
      int scan = pos;
      while (scan < len - 1) {
        if (!isHtmlAsciiWhitespace(rawHtml.codeUnitAt(scan))) {
          return _RawHtmlDirective.none;
        }
        scan++;
      }
    }
  }
  final String tag = rawHtml.substring(nameStart, pos).toLowerCase();
  final bool isSelfClosing = !isClosing && len >= 4 && rawHtml.endsWith('/>');
  switch (tag) {
    case 'u':
    case 'ins':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeUnderline);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openUnderline);
    case 'del':
    case 's':
    case 'strike':
      if (isClosing) {
        return const _RawHtmlDirective(
          _RawHtmlDirectiveKind.closeStrikethrough,
        );
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openStrikethrough);
    case 'strong':
    case 'b':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeStrong);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openStrong);
    case 'em':
    case 'i':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeEmphasis);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openEmphasis);
    case 'cite':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeCite);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openCite);
    case 'dfn':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeDfn);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openDfn);
    case 'small':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeSmall);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openSmall);
    case 'q':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeQuote);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openQuote);
    case 'code':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeCode);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openCode);
    case 'tt':
      if (!resolveHtml) {
        return _RawHtmlDirective.none;
      }
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeCode);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openCode);
    case 'samp':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeSamp);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openSamp);
    case 'var':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeVar);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openVar);
    case 'mark':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeHighlight);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openHighlight);
    case 'sub':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeSubscript);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openSubscript);
    case 'sup':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeSuperscript);
      }
      return isSelfClosing
          ? _RawHtmlDirective.none
          : const _RawHtmlDirective(_RawHtmlDirectiveKind.openSuperscript);
    case 'abbr':
      if (isClosing) {
        return const _RawHtmlDirective(_RawHtmlDirectiveKind.closeAbbr);
      }
      return _parseAbbrOpenDirective(
        rawHtml,
        pos,
        len - 1,
        htmlTokenProfileFor(resolveHtml: resolveHtml),
      );
    case 'a':
      if (isClosing) {
        return _RawHtmlDirective.none;
      }
      final RegExpMatch? match = _rawAnchorAttrPattern.firstMatch(rawHtml);
      final String? id = match?.group(1) ?? match?.group(2);
      if (id != null && id.isNotEmpty) {
        return _RawHtmlDirective(_RawHtmlDirectiveKind.anchor, id);
      }
      return _RawHtmlDirective.none;
    default:
      return _RawHtmlDirective.none;
  }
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
