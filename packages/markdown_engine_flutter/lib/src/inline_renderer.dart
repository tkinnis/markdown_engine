import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
// Keeps Tooltip compatibility with Flutter 3.32-3.50+ callers.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' show Tooltip;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show rawAnchorHasExplicitId, rawLinkAnchorId, rawLinkAnchorName;
// ignore: implementation_imports
import 'package:markdown_engine/src/entities.dart' show decodeHtmlEntities;
// ignore: implementation_imports
import 'package:markdown_engine/src/security.dart'
    show SrcsetCandidate, parseSrcsetCandidates;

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
  final List<InlineSpan> spans = _buildSimpleInlineChildren(
    nodes,
    effectiveStyle,
    theme,
    plainBuffer,
    cachedCodeSpanStyle: cachedCodeSpanStyle,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  return (
    span: TextSpan(style: effectiveStyle, children: spans),
    plainText: plainBuffer.toString(),
  );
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

String? _trySinglePlainText(
  List<MarkdownInlineNode> nodes, {
  bool softBreakAsHardBreak = false,
}) {
  if (nodes.length == 1) {
    final MarkdownInlineNode single = nodes.first;
    return switch (single) {
      TextNode() => single.text,
      SoftBreakNode() => softBreakAsHardBreak ? '\n' : ' ',
      HardBreakNode() || InlineBreakNode() => '\n',
      _ => null,
    };
  }
  return null;
}

void _appendStyledSimpleSpan(
  List<InlineSpan> result,
  List<MarkdownInlineNode> children,
  TextStyle childStyle,
  MarkdownThemeData theme,
  StringBuffer plainBuffer, {
  bool softBreakAsHardBreak = false,
}) {
  final String? singleChild = _trySinglePlainText(
    children,
    softBreakAsHardBreak: softBreakAsHardBreak,
  );
  if (singleChild != null) {
    plainBuffer.write(singleChild);
    result.add(TextSpan(text: singleChild, style: childStyle));
    return;
  }
  result.add(
    TextSpan(
      style: childStyle,
      children: _buildSimpleInlineChildren(
        children,
        childStyle,
        theme,
        plainBuffer,
        softBreakAsHardBreak: softBreakAsHardBreak,
      ),
    ),
  );
}

List<InlineSpan> _buildSimpleInlineChildren(
  List<MarkdownInlineNode> nodes,
  TextStyle style,
  MarkdownThemeData theme,
  StringBuffer plainBuffer, {
  TextStyle? cachedCodeSpanStyle,
  bool softBreakAsHardBreak = false,
}) {
  final String softBreakPiece = softBreakAsHardBreak ? '\n' : ' ';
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
        pushPlain(node.text);
      case SoftBreakNode():
        pushPlain(softBreakPiece);
      case HardBreakNode():
      case InlineBreakNode():
        pushPlain('\n');
      case CodeSpanNode():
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
  EdgeInsetsGeometry? contentPadding,
  double? minWidth,
  double? maxWidth,
  List<InlineSpan>? trailingSpans,
  SourceSpan? positionSpan,
  bool resolveHtml = false,
  bool softBreakAsHardBreak = false,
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
      contentPadding: contentPadding,
      minWidth: minWidth,
      maxWidth: maxWidth,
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
  );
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

  @override
  State<MarkdownInlineText> createState() => _MarkdownInlineTextState();
}

final class _TrackedRecognizer {
  const _TrackedRecognizer(this.key, this.recognizer);

  final String key;
  final TapGestureRecognizer recognizer;
}

final class _InlineBuildAccumulator {
  _InlineBuildAccumulator(this.env);

  final MarkdownRenderEnvironment env;
  bool hasWidgetSpan = false;
}

enum _InlineHtmlStyleTag {
  underline,
  strikethrough,
  strong,
  emphasis,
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
  static const Map<ShortcutActivator, Intent> _linkActivateShortcuts =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      };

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
        widget.softBreakAsHardBreak == _cachedSoftBreakAsHardBreak) {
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
      onLinkTap: null,
      isLink: false,
      linkUrl: null,
      recognizerPool: pool,
      nextRecognizers: nextRecognizers,
      acc: acc,
    );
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

  static bool _containsVisualMediaInline(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode node in nodes) {
      if (_nodeContainsVisualMedia(node)) {
        return true;
      }
    }
    return false;
  }

  static bool _nodeContainsVisualMedia(MarkdownInlineNode node) {
    return switch (node) {
      ImageNode() || PictureInlineNode() => true,
      RawHtmlInlineNode(:final String html) =>
        tryParseHtmlImageTag(html) != null,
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
      ) => _containsVisualMediaInline(children),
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
    required TapGestureRecognizer? linkRecognizer,
    required VoidCallback? onLinkTap,
    required bool isLink,
    required Uri? linkUrl,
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
          case _RawHtmlDirectiveKind.closeUnderline:
            tagStack?.pop(_InlineHtmlStyleTag.underline);
          case _RawHtmlDirectiveKind.openStrikethrough:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.strikethrough);
          case _RawHtmlDirectiveKind.closeStrikethrough:
            tagStack?.pop(_InlineHtmlStyleTag.strikethrough);
          case _RawHtmlDirectiveKind.openStrong:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.strong);
          case _RawHtmlDirectiveKind.closeStrong:
            tagStack?.pop(_InlineHtmlStyleTag.strong);
          case _RawHtmlDirectiveKind.openEmphasis:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.emphasis);
          case _RawHtmlDirectiveKind.closeEmphasis:
            tagStack?.pop(_InlineHtmlStyleTag.emphasis);
          case _RawHtmlDirectiveKind.openSmall:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.small);
          case _RawHtmlDirectiveKind.closeSmall:
            tagStack?.pop(_InlineHtmlStyleTag.small);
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
            }
          case _RawHtmlDirectiveKind.openCode:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.code);
          case _RawHtmlDirectiveKind.closeCode:
            tagStack?.pop(_InlineHtmlStyleTag.code);
          case _RawHtmlDirectiveKind.openSamp:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.samp);
          case _RawHtmlDirectiveKind.closeSamp:
            tagStack?.pop(_InlineHtmlStyleTag.samp);
          case _RawHtmlDirectiveKind.openVar:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.variable);
          case _RawHtmlDirectiveKind.closeVar:
            tagStack?.pop(_InlineHtmlStyleTag.variable);
          case _RawHtmlDirectiveKind.openHighlight:
            (tagStack ??= _htmlStyleStack(
              style,
              isLink: isLink,
            )).push(_InlineHtmlStyleTag.highlight);
          case _RawHtmlDirectiveKind.closeHighlight:
            tagStack?.pop(_InlineHtmlStyleTag.highlight);
          case _RawHtmlDirectiveKind.openSubscript:
          case _RawHtmlDirectiveKind.openSuperscript:
            if (inlineHtmlDepth >= _maxInlineHtmlDepth) {
              break;
            }
            rawPairCloseByOpen ??= _computeRawHtmlPairCloses(
              nodes,
              start,
              limit,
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
                    isSuperscript: isSuperscript,
                    linkRecognizer: linkRecognizer,
                    onLinkTap: onLinkTap,
                    isLink: isLink,
                    linkUrl: linkUrl,
                    underlineLinkText: underlineLinkText,
                    recognizerPool: recognizerPool,
                    nextRecognizers: nextRecognizers,
                    acc: acc,
                  ),
                );
              }
              i = closeIndex;
            }
          case _RawHtmlDirectiveKind.closeSubscript:
          case _RawHtmlDirectiveKind.closeSuperscript:
            break;
          case _RawHtmlDirectiveKind.openAbbr:
            if (inlineHtmlDepth >= _maxInlineHtmlDepth) {
              break;
            }
            rawPairCloseByOpen ??= _computeRawHtmlPairCloses(
              nodes,
              start,
              limit,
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
                      linkRecognizer: linkRecognizer,
                      onLinkTap: onLinkTap,
                      isLink: isLink,
                      linkUrl: linkUrl,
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
                      rawPairCloseByOpen: rawPairCloseByOpen,
                      inlineHtmlDepth: inlineHtmlDepth + 1,
                      linkRecognizer: linkRecognizer,
                      onLinkTap: onLinkTap,
                      isLink: isLink,
                      linkUrl: linkUrl,
                      underlineLinkText: underlineLinkText,
                      recognizerPool: recognizerPool,
                      nextRecognizers: nextRecognizers,
                      acc: acc,
                    ),
                  );
                }
              }
              i = closeIndex;
            }
          case _RawHtmlDirectiveKind.closeAbbr:
            break;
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
          case _RawHtmlDirectiveKind.none:
            break;
        }
        continue;
      }

      result.add(
        _buildInline(
          context,
          node,
          activeStyle,
          inlineHtmlDepth: inlineHtmlDepth,
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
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
    required TapGestureRecognizer? linkRecognizer,
    required VoidCallback? onLinkTap,
    required bool isLink,
    required Uri? linkUrl,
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
          underlineLinkText && _containsVisualMediaInline(children);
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
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
          underlineLinkText: hasChildMedia,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        ),
      );
    }

    switch (node) {
      case TextNode():
        return TextSpan(
          text: node.text,
          style: _applyLinkUnderline(style, underlineLinkText),
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
      case SoftBreakNode():
        if (widget.softBreakAsHardBreak) {
          return TextSpan(text: '\n', style: style);
        }
        return TextSpan(
          text: ' ',
          style: _applyLinkUnderline(style, underlineLinkText),
          recognizer: linkRecognizer,
          mouseCursor: linkCursor,
        );
      case HardBreakNode():
      case InlineBreakNode():
        return TextSpan(text: '\n', style: style);
      case CodeSpanNode():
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
          isSuperscript: false,
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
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
          isSuperscript: true,
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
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
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
      case ImageNode():
        acc.hasWidgetSpan = true;
        return WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          style: const TextStyle(decoration: TextDecoration.none),
          child: _wrapWidgetWithLink(
            buildMarkdownImageWidget(
              context: context,
              node: node,
              theme: theme,
              delegates: delegates,
              urlPolicy: widget.urlPolicy,
              remoteImagesApproved: widget.remoteImagesApproved,
              onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
              linkDestination: _enclosingLinkDestination,
            ),
            onLinkTap: onLinkTap,
            isLink: isLink,
            linkUrl: linkUrl,
          ),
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
        return WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          style: const TextStyle(decoration: TextDecoration.none),
          child: _wrapWidgetWithLink(
            buildMarkdownImageWidget(
              context: context,
              node: syntheticImage,
              theme: theme,
              delegates: delegates,
              urlPolicy: widget.urlPolicy,
              remoteImagesApproved: widget.remoteImagesApproved,
              onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
              linkDestination: _enclosingLinkDestination,
            ),
            onLinkTap: onLinkTap,
            isLink: isLink,
            linkUrl: linkUrl,
          ),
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
          }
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
          return WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            style: style,
            child: _wrapWidgetWithLink(
              builtInMath,
              onLinkTap: onLinkTap,
              isLink: isLink,
              linkUrl: linkUrl,
            ),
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
        return WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: _wrapWidgetWithLink(
            mathChip,
            onLinkTap: onLinkTap,
            isLink: isLink,
            linkUrl: linkUrl,
          ),
        );
      case FootnoteRefNode():
        acc.hasWidgetSpan = true;
        return _buildFootnoteRefSpan(node, style);
      case KbdInlineNode():
        acc.hasWidgetSpan = true;
        final double baseSize = style.fontSize ?? theme.fontSize;
        final MarkdownChromeMetrics chrome = theme.chromeMetrics;
        final TextStyle kbdStyle = style.copyWith(
          fontFamily: theme.effectiveCodeFontFamily,
          fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
          fontSize: baseSize * chrome.kbdFontScale,
          height: chrome.kbdLineHeight,
          color: linkRecognizer != null
              ? style.color
              : theme.effectiveCodeForeground,
        );
        final List<InlineSpan> kbdChildren = _buildInlines(
          context,
          node.children,
          kbdStyle,
          inlineHtmlDepth: inlineHtmlDepth,
          linkRecognizer: null,
          onLinkTap: null,
          isLink: false,
          linkUrl: null,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        );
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
        return WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: _wrapWidgetWithLink(
            keycap,
            onLinkTap: onLinkTap,
            isLink: isLink,
            linkUrl: linkUrl,
          ),
        );
      case AbbrInlineNode():
        return _buildAbbrSpan(
          context,
          node.children,
          style,
          node: node,
          title: node.title,
          inlineHtmlDepth: inlineHtmlDepth,
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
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
              linkRecognizer: linkRecognizer,
              onLinkTap: onLinkTap,
              isLink: isLink,
              linkUrl: linkUrl,
              underlineLinkText: underlineLinkText,
              recognizerPool: recognizerPool,
              nextRecognizers: nextRecognizers,
              acc: acc,
            ),
          ],
        );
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
    Map<int, int>? rawPairCloseByOpen,
    required int inlineHtmlDepth,
    required bool isSuperscript,
    required TapGestureRecognizer? linkRecognizer,
    required VoidCallback? onLinkTap,
    required bool isLink,
    required Uri? linkUrl,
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
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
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
    final List<InlineSpan> childSpans = _buildInlines(
      context,
      nodes,
      scriptStyle,
      start: start,
      end: end,
      rawPairCloseByOpen: rawPairCloseByOpen,
      inlineHtmlDepth: inlineHtmlDepth + 1,
      linkRecognizer: null,
      onLinkTap: null,
      isLink: false,
      linkUrl: null,
      underlineLinkText: underlineLinkText,
      recognizerPool: recognizerPool,
      nextRecognizers: nextRecognizers,
      acc: acc,
    );
    final double dy = isSuperscript
        ? -baseSize * chrome.superscriptOffsetFactor
        : baseSize * chrome.subscriptOffsetFactor;
    final Widget scriptWidget = Transform.translate(
      offset: Offset(0.0, dy),
      child: MarkdownRichText.rich(
        TextSpan(style: scriptStyle, children: childSpans),
      ),
    );
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: _wrapWidgetWithLink(
        scriptWidget,
        onLinkTap: onLinkTap,
        isLink: isLink,
        linkUrl: linkUrl,
      ),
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
    required TapGestureRecognizer? linkRecognizer,
    required VoidCallback? onLinkTap,
    required bool isLink,
    required Uri? linkUrl,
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
          linkRecognizer: linkRecognizer,
          onLinkTap: onLinkTap,
          isLink: isLink,
          linkUrl: linkUrl,
          recognizerPool: recognizerPool,
          nextRecognizers: nextRecognizers,
          acc: acc,
        ),
      );
    }
    acc.hasWidgetSpan = true;
    final List<InlineSpan> abbrChildren = _buildInlines(
      context,
      nodes,
      abbrStyle,
      start: start,
      end: limit,
      rawPairCloseByOpen: rawPairCloseByOpen,
      inlineHtmlDepth: inlineHtmlDepth + 1,
      linkRecognizer: null,
      onLinkTap: null,
      isLink: false,
      linkUrl: null,
      recognizerPool: recognizerPool,
      nextRecognizers: nextRecognizers,
      acc: acc,
    );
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
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: _wrapWidgetWithLink(
        semanticAbbr,
        onLinkTap: onLinkTap,
        isLink: isLink,
        linkUrl: linkUrl,
      ),
    );
  }

  /// Destination of the live link whose children are being built, read by
  /// the image cases so a request builder sees its enclosing link.
  String? _enclosingLinkDestination;

  InlineSpan _buildLinkSpan(
    BuildContext context,
    LinkNode node,
    TextStyle style, {
    int inlineHtmlDepth = 0,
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
        linkRecognizer: null,
        onLinkTap: null,
        isLink: false,
        linkUrl: null,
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
    final bool hasVisualMedia = _containsVisualMediaInline(node.children);
    final TextStyle linkStyle = hasVisualMedia
        ? style.copyWith(color: linkColor)
        : _applyLinkUnderline(style.copyWith(color: linkColor), true);

    final String? outerLinkDestination = _enclosingLinkDestination;
    _enclosingLinkDestination = destination;
    final List<InlineSpan> linkChildren;
    try {
      linkChildren = _buildInlines(
        context,
        node.children,
        linkStyle,
        inlineHtmlDepth: inlineHtmlDepth,
        linkRecognizer: recognizer,
        onLinkTap: onTap,
        isLink: true,
        linkUrl: parsedUri,
        underlineLinkText: hasVisualMedia,
        recognizerPool: recognizerPool,
        nextRecognizers: nextRecognizers,
        acc: acc,
      );
    } finally {
      _enclosingLinkDestination = outerLinkDestination;
    }
    return TextSpan(
      style: linkStyle,
      children: anchorSpan == null
          ? linkChildren
          : <InlineSpan>[anchorSpan, ...linkChildren],
    );
  }

  InlineSpan _buildFootnoteRefSpan(FootnoteRefNode node, TextStyle style) {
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

  Widget _wrapWidgetWithLink(
    Widget child, {
    required VoidCallback? onLinkTap,
    required bool isLink,
    Uri? linkUrl,
  }) {
    Widget current = child;
    if (onLinkTap != null) {
      current = FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        shortcuts: _linkActivateShortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent _) {
              onLinkTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onLinkTap,
          child: DefaultSelectionStyle.merge(
            mouseCursor: SystemMouseCursors.click,
            child: current,
          ),
        ),
      );
    }
    if (isLink) {
      current = Semantics(
        link: true,
        linkUrl: linkUrl,
        onTap: onLinkTap,
        child: current,
      );
    }
    return current;
  }
}

/// Builds a security-gated image widget respecting [MarkdownUrlPolicy],
/// [MarkdownImagePolicy], and optional [MarkdownBuilderDelegates.imageBuilder].
Widget buildMarkdownImageWidget({
  required BuildContext context,
  required ImageNode node,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required MarkdownUrlPolicy urlPolicy,
  required bool remoteImagesApproved,
  VoidCallback? onRequestLoadRemoteImages,
  String? linkDestination,
}) {
  final String destination = stripUrlControlAndWhitespace(node.destination);
  final MarkdownUrlPolicy imagePolicy = delegates.imageUrlPolicy ?? urlPolicy;
  final bool disallowed =
      destination.isEmpty || !imagePolicy.isAllowed(destination);
  final bool isRemote =
      !disallowed && MarkdownBuilderDelegates.isRemoteImageUrl(destination);
  final MarkdownImageRefusal? refusal = disallowed
      ? MarkdownImageRefusal.disallowedUrl
      : _remoteRefusal(
          delegates,
          isRemote: isRemote,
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
    linkDestination: linkDestination,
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

Widget _drawImage({
  required BuildContext context,
  required ImageNode node,
  required MarkdownThemeData theme,
  required MarkdownBuilderDelegates delegates,
  required String destination,
  required bool isRemote,
  required MarkdownImageRefusal? refusal,
  VoidCallback? onRequestLoadRemoteImages,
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

  if (destination.toLowerCase().startsWith('data:image/')) {
    final Uint8List? bytes = _decodeSafeDataImage(destination);
    if (bytes != null) {
      final Image image = Image.memory(
        bytes,
        width: explicitWidth,
        height: explicitHeight,
        fit: BoxFit.contain,
        semanticLabel: node.alt.isEmpty ? null : node.alt,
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
      semanticLabel: node.alt.isEmpty ? null : node.alt,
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

final class _ImagePlaceholderCard extends StatelessWidget {
  const _ImagePlaceholderCard({
    required this.theme,
    required this.title,
    required this.subtitle,
    required this.allowLoadAction,
    this.onLoadPressed,
  });

  final MarkdownThemeData theme;
  final String title;
  final String subtitle;
  final bool allowLoadAction;
  final VoidCallback? onLoadPressed;

  @override
  Widget build(BuildContext context) {
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    return SelectionContainer.disabled(
      child: Semantics(
        container: true,
        label: title,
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
              ExcludeSemantics(
                child: Column(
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
ImageNode? tryParseHtmlImageTag(String rawHtml) {
  final RegExpMatch? tagMatch = _rawImgTagPattern.firstMatch(rawHtml.trim());
  if (tagMatch == null) {
    return null;
  }
  final String attrs = tagMatch.group(1) ?? '';
  String? src;
  String alt = '';
  String? title;
  int? width;
  int? height;

  for (final RegExpMatch match in _rawHtmlAttrPattern.allMatches(attrs)) {
    final String name = (match.group(1) ?? '').toLowerCase();
    final String value = decodeHtmlEntities(
      match.group(2) ?? match.group(3) ?? match.group(4) ?? '',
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

bool _isInlineHtmlWhitespace(int cu) =>
    cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0C || cu == 0x0D;

const int _maxInlineHtmlDepth = 32;

Map<int, int> _computeRawHtmlPairCloses(
  List<MarkdownInlineNode> nodes,
  int start,
  int limit,
) {
  final Map<int, int> closeByOpen = <int, int>{};
  final List<int> subStack = <int>[];
  final List<int> supStack = <int>[];
  final List<int> abbrStack = <int>[];

  for (int i = start; i < limit; i++) {
    final MarkdownInlineNode candidate = nodes[i];
    if (candidate is! RawHtmlInlineNode) {
      continue;
    }
    switch (_parseRawHtmlDirective(candidate.html).kind) {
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

_RawHtmlDirective _parseAbbrOpenDirective(String rawHtml, int start, int end) {
  int i = start;
  String? title;
  bool selfClosing = false;

  while (i < end) {
    while (i < end && _isInlineHtmlWhitespace(rawHtml.codeUnitAt(i))) {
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
      if (_isInlineHtmlWhitespace(c) || c == 0x3D || c == 0x2F) {
        break;
      }
      i++;
    }
    if (i == attrNameStart) {
      i++;
      continue;
    }
    final String attrName = rawHtml.substring(attrNameStart, i).toLowerCase();
    while (i < end && _isInlineHtmlWhitespace(rawHtml.codeUnitAt(i))) {
      i++;
    }
    String rawVal = '';
    if (i < end && rawHtml.codeUnitAt(i) == 0x3D) {
      i++;
      while (i < end && _isInlineHtmlWhitespace(rawHtml.codeUnitAt(i))) {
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
          while (i < end && !_isInlineHtmlWhitespace(rawHtml.codeUnitAt(i))) {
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
      title = decodeHtmlEntities(rawVal).trim();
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
    if (!_isInlineHtmlWhitespace(afterCu) && (isClosing || afterCu != 0x2F)) {
      return _RawHtmlDirective.none;
    }
    if (isClosing) {
      int scan = pos;
      while (scan < len - 1) {
        if (!_isInlineHtmlWhitespace(rawHtml.codeUnitAt(scan))) {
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
      return _parseAbbrOpenDirective(rawHtml, pos, len - 1);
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
