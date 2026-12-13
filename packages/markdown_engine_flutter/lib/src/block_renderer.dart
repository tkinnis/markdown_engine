import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, precisionErrorTolerance;
import 'package:flutter/rendering.dart' show SelectionRegistrar;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        forEachActiveTableCell,
        htmlBlockResolutionOptions,
        rawAlignedAnchorId,
        rawDetailsHasSummaryElement,
        rawHtmlBlockOptions,
        rawPreResolvedHtmlFragment,
        rawTableCellIsHtmlHeader,
        resolveHtmlBlockFragment,
        tableColumnCount,
        tableHasColspan;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart'
    show MarkdownFloatSide, floatSideOf;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlBlockEntry, ResolvedHtmlFragment, parseHtmlBlockFragment;

import 'block_anchor_registry.dart';
import 'block_scope.dart';
import 'built_in_math.dart';
import 'built_in_mermaid.dart';
import 'controller.dart';
import 'delegates.dart';
import 'fast_text.dart';
import 'inline_renderer.dart';
import 'list_bullet.dart';
import 'render_options.dart';
import 'row_repaint.dart';
import 'table_span_layout.dart';
import 'theme.dart';

/// Shared rendering configuration passed recursively through block builders.
@immutable
final class MarkdownBlockRenderContext {
  /// Creates a [MarkdownBlockRenderContext].
  const MarkdownBlockRenderContext({
    required this.theme,
    required this.delegates,
    required this.urlPolicy,
    this.headingSlugStyle = MarkdownSlugStyle.engine,
    this.resolveHtml = false,
    this.renderOptions = const MarkdownRenderOptions(),
    this.controller,
    this.blockRegistry,
    this.textAlign = TextAlign.start,
    this.listDepth = 0,
    this.remoteImagesApproved = false,
    this.onRequestLoadRemoteImages,
    this.streamActiveListenable,
    this.environment,
    this.resolvedBodyStyle,
    this.spanRoot,
    this.suppressNestedBlockScope = false,
    this.inlinePositionSpan,
    this.softBreakAsHardBreak = false,
    this.blockAnchors,
    this.listMarkerPainters,
    this.adaptiveRowBoundaries = false,
    this.documentOptions,
    this.nestedInsetMemo,
    this.nestedInsetCheckedShallow = false,
  }) : nestedBlockWrap =
           (spanRoot != null && !suppressNestedBlockScope ? 1 : 0) |
           (blockAnchors != null && !suppressNestedBlockScope ? 2 : 0);

  /// Active visual theme.
  final MarkdownThemeData theme;

  /// Pluggable builders and security callbacks.
  final MarkdownBuilderDelegates delegates;

  /// Effective URL policy gating interactive links and images.
  final MarkdownUrlPolicy urlPolicy;

  /// Heading anchor slug style from the active document's options.
  final MarkdownSlugStyle headingSlugStyle;

  /// Whether the active document was parsed with `MarkdownOptions.resolveHtml`.
  final bool resolveHtml;

  /// Render-only options controlling viewport and presentation behavior.
  final MarkdownRenderOptions renderOptions;

  /// Optional navigation and reading-place controller.
  final MarkdownController? controller;

  /// Optional controller that only records the mounted top-level blocks of
  /// views without a [controller]; it never routes taps or anchors.
  final MarkdownController? blockRegistry;

  /// Controller that receives top-level block registrations.
  MarkdownController? get blockController => controller ?? blockRegistry;

  /// Inherited horizontal alignment from enclosing containers.
  final TextAlign textAlign;

  /// Current list nesting depth (`0` at top level).
  final int listDepth;

  /// Whether remote images were locally approved in `ask` mode.
  final bool remoteImagesApproved;

  /// Callback invoked when the user approves remote images in `ask` mode.
  final VoidCallback? onRequestLoadRemoteImages;

  /// Optional listenable reporting whether an enclosing stream is currently
  /// active (`true` while unfinished, `false` once finished), or `null` on
  /// non-streaming views.
  final ValueListenable<bool>? streamActiveListenable;

  /// Pre-resolved ambient Flutter environment hoisted at the document root.
  final MarkdownRenderEnvironment? environment;

  /// Optional pre-merged body text style avoiding repeated `TextStyle.merge`.
  final TextStyle? resolvedBodyStyle;

  /// Optional top-level [RootBlockSpanHandle] owning canonical nested child
  /// span handles inside this block subtree.
  final RootBlockSpanHandle? spanRoot;

  /// Whether nested child blocks inherit the enclosing [MarkdownBlockScope]
  /// instead of creating nested [ChildBlockSpanHandle] scopes (used for
  /// synthetic `SourceSpan.zero` HTML fragment entries).
  final bool suppressNestedBlockScope;

  /// Optional enclosing [HtmlBlockNode] span forwarded to [MarkdownInlineText]
  /// when `buildersReadPositionsLate` is `false` and inline consumer builders
  /// are active, so memoized HTML fragment inlines re-run consumer builders
  /// across position shifts.
  final SourceSpan? inlinePositionSpan;

  /// Whether soft line breaks render as hard line breaks, from the active
  /// document's options.
  final bool softBreakAsHardBreak;

  /// The host's registry of nested-block render boxes, or `null` when the
  /// host tracks none.
  final MarkdownBlockAnchorRegistry? blockAnchors;

  /// The host's painters of unordered list markers, or `null` when the host
  /// owns none and each marker is a text leaf of its own.
  final ListMarkerPainters? listMarkerPainters;

  /// Whether each top-level row's padding may become the row's own repaint
  /// boundary (see [MarkdownRowPadding]), as in a reading `MarkdownView`.
  final bool adaptiveRowBoundaries;

  /// Active document's parse options, used as fallback when resolving
  /// manually constructed [HtmlBlockNode]s that carry no embedded parse
  /// options.
  final MarkdownOptions? documentOptions;

  /// Subtree-scoped memo of total descendant container horizontal insets
  /// (keyed by `node.contentIdentity`), populated in a single pre-pass on any
  /// container reaching nesting depth `>= 3` and `null` on shallow subtrees.
  final Map<Object, double>? nestedInsetMemo;

  /// Whether an enclosing container has already verified that this subtree
  /// stays below the deep-nesting threshold, avoiding redundant descendant
  /// scans.
  final bool nestedInsetCheckedShallow;

  /// What wraps a block built inside another block, from this context's own
  /// fields: bit `1` a [MarkdownBlockScope] on [spanRoot], bit `2` a
  /// [MarkdownBlockAnchor] in [blockAnchors]; `0` when nothing does.
  final int nestedBlockWrap;

  /// Returns a derived context with selected fields overridden.
  MarkdownBlockRenderContext copyWith({
    MarkdownThemeData? theme,
    MarkdownRenderOptions? renderOptions,
    TextAlign? textAlign,
    int? listDepth,
    TextStyle? resolvedBodyStyle,
  }) {
    final MarkdownThemeData nextTheme = theme ?? this.theme;
    final TextStyle? nextBodyStyle =
        resolvedBodyStyle ??
        (theme != null && environment != null
            ? environment!.resolveTextStyle(nextTheme.bodyTextStyle())
            : (theme == null ? this.resolvedBodyStyle : null));
    return MarkdownBlockRenderContext(
      theme: nextTheme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions ?? this.renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign ?? this.textAlign,
      listDepth: listDepth ?? this.listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: environment,
      resolvedBodyStyle: nextBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
    );
  }

  /// Returns a derived context carrying [memo] for a deeply nested container
  /// subtree.
  MarkdownBlockRenderContext withNestedInsetMemo(Map<Object, double> memo) {
    if (identical(nestedInsetMemo, memo)) {
      return this;
    }
    return MarkdownBlockRenderContext(
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign,
      listDepth: listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: environment,
      resolvedBodyStyle: resolvedBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: memo,
      nestedInsetCheckedShallow: false,
    );
  }

  /// Returns a derived context marking this subtree as already verified shallow
  /// so descendant containers skip deep-nesting scans.
  MarkdownBlockRenderContext withShallowNestedSubtree() {
    if (nestedInsetCheckedShallow || nestedInsetMemo != null) {
      return this;
    }
    return MarkdownBlockRenderContext(
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign,
      listDepth: listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: environment,
      resolvedBodyStyle: resolvedBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: null,
      nestedInsetCheckedShallow: true,
    );
  }

  /// Returns a derived context whose environment registers selectables with
  /// [registrar], or `this` when it already does or has no environment.
  MarkdownBlockRenderContext withSelectionRegistrar(
    SelectionRegistrar? registrar,
  ) {
    final MarkdownRenderEnvironment? env = environment;
    if (env == null || identical(env.selectionRegistrar, registrar)) {
      return this;
    }
    return MarkdownBlockRenderContext(
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign,
      listDepth: listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: env.withSelectionRegistrar(registrar),
      resolvedBodyStyle: resolvedBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
    );
  }

  /// Returns a derived context bound to [spanRoot].
  MarkdownBlockRenderContext withSpanRoot(RootBlockSpanHandle? spanRoot) {
    if (identical(this.spanRoot, spanRoot)) {
      return this;
    }
    return MarkdownBlockRenderContext(
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign,
      listDepth: listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: environment,
      resolvedBodyStyle: resolvedBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
    );
  }

  /// Returns a derived context that suppresses nested block scopes on
  /// descendant synthetic blocks.
  MarkdownBlockRenderContext withSuppressNestedBlockScope() {
    if (suppressNestedBlockScope) {
      return this;
    }
    return MarkdownBlockRenderContext(
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign,
      listDepth: listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: environment,
      resolvedBodyStyle: resolvedBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: true,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
    );
  }

  /// Returns a derived context carrying [inlinePositionSpan] for descendant
  /// inline runs whose node list is memoized across enclosing block shifts.
  MarkdownBlockRenderContext withInlinePositionSpan(
    SourceSpan? inlinePositionSpan,
  ) {
    if (this.inlinePositionSpan == inlinePositionSpan) {
      return this;
    }
    return MarkdownBlockRenderContext(
      theme: theme,
      delegates: delegates,
      urlPolicy: urlPolicy,
      headingSlugStyle: headingSlugStyle,
      resolveHtml: resolveHtml,
      renderOptions: renderOptions,
      controller: controller,
      blockRegistry: blockRegistry,
      textAlign: textAlign,
      listDepth: listDepth,
      remoteImagesApproved: remoteImagesApproved,
      onRequestLoadRemoteImages: onRequestLoadRemoteImages,
      streamActiveListenable: streamActiveListenable,
      environment: environment,
      resolvedBodyStyle: resolvedBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      listMarkerPainters: listMarkerPainters,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownBlockRenderContext &&
          theme == other.theme &&
          delegates == other.delegates &&
          urlPolicy == other.urlPolicy &&
          headingSlugStyle == other.headingSlugStyle &&
          resolveHtml == other.resolveHtml &&
          renderOptions == other.renderOptions &&
          identical(controller, other.controller) &&
          identical(blockRegistry, other.blockRegistry) &&
          textAlign == other.textAlign &&
          listDepth == other.listDepth &&
          remoteImagesApproved == other.remoteImagesApproved &&
          onRequestLoadRemoteImages == other.onRequestLoadRemoteImages &&
          identical(streamActiveListenable, other.streamActiveListenable) &&
          environment == other.environment &&
          resolvedBodyStyle == other.resolvedBodyStyle &&
          identical(spanRoot, other.spanRoot) &&
          suppressNestedBlockScope == other.suppressNestedBlockScope &&
          inlinePositionSpan == other.inlinePositionSpan &&
          softBreakAsHardBreak == other.softBreakAsHardBreak &&
          identical(blockAnchors, other.blockAnchors) &&
          identical(listMarkerPainters, other.listMarkerPainters) &&
          adaptiveRowBoundaries == other.adaptiveRowBoundaries &&
          documentOptions == other.documentOptions &&
          (nestedInsetMemo != null) == (other.nestedInsetMemo != null) &&
          nestedInsetCheckedShallow == other.nestedInsetCheckedShallow;

  @override
  int get hashCode => Object.hash(
    theme,
    delegates,
    urlPolicy,
    headingSlugStyle,
    resolveHtml,
    renderOptions,
    controller,
    blockRegistry,
    textAlign,
    listDepth,
    remoteImagesApproved,
    onRequestLoadRemoteImages,
    streamActiveListenable,
    environment,
    resolvedBodyStyle,
    spanRoot,
    suppressNestedBlockScope,
    inlinePositionSpan,
    softBreakAsHardBreak,
    Object.hash(
      blockAnchors,
      listMarkerPainters,
      adaptiveRowBoundaries,
      documentOptions,
      nestedInsetMemo != null,
      nestedInsetCheckedShallow,
    ),
  );
}

bool _headingRegistrationChanged(
  MarkdownBlockNode oldNode,
  MarkdownBlockNode newNode,
) {
  if (oldNode is HeadingNode && newNode is HeadingNode) {
    return oldNode.level != newNode.level ||
        oldNode.slug != newNode.slug ||
        oldNode.explicitId != newNode.explicitId ||
        oldNode.text != newNode.text;
  }
  return oldNode is HeadingNode || newNode is HeadingNode;
}

/// Builds a top-level Markdown block widget, avoiding stateful wrapper
/// overhead when [MarkdownBlockRenderContext.controller] is `null`.
Widget buildTopLevelMarkdownBlockWidget({
  Key? key,
  required MarkdownBlockNode node,
  required MarkdownBlockRenderContext renderContext,
  required double bottomSpacing,
  required Widget prebuiltInner,
  BlockSpanHandle? spanHandle,
}) {
  if (renderContext.blockController != null) {
    return MarkdownTopLevelBlockWidget(
      key: key,
      node: node,
      renderContext: renderContext,
      bottomSpacing: bottomSpacing,
      prebuiltInner: prebuiltInner,
      spanHandle: spanHandle,
    );
  }
  final Widget scopedInner = spanHandle != null
      ? buildHandledMarkdownBlockScope(handle: spanHandle, child: prebuiltInner)
      : prebuiltInner;
  if (bottomSpacing <= 0.0 && key == null) {
    return scopedInner;
  }
  return MarkdownRowPadding(
    key: key,
    padding: bottomSpacing <= 0.0
        ? EdgeInsets.zero
        : EdgeInsets.only(bottom: bottomSpacing),
    adaptive: renderContext.adaptiveRowBoundaries,
    child: scopedInner,
  );
}

/// Top-level block wrapper registering its [MarkdownBlockNode.blockId] with
/// [MarkdownController] while mounted inside a sliver or column.
final class MarkdownTopLevelBlockWidget extends StatefulWidget {
  /// Creates a [MarkdownTopLevelBlockWidget].
  const MarkdownTopLevelBlockWidget({
    super.key,
    required this.node,
    required this.renderContext,
    required this.bottomSpacing,
    required this.prebuiltInner,
    this.spanHandle,
  });

  /// Block AST node to render.
  final MarkdownBlockNode node;

  /// Shared rendering context.
  final MarkdownBlockRenderContext renderContext;

  /// Bottom spacing applied after this block (`0.0` for the final block).
  final double bottomSpacing;

  /// Pre-built inner block widget reused across bottom-spacing edits.
  final Widget prebuiltInner;

  /// Optional handle backing this block's [MarkdownBlockScope].
  final BlockSpanHandle? spanHandle;

  @override
  State<MarkdownTopLevelBlockWidget> createState() =>
      _MarkdownTopLevelBlockWidgetState();
}

final class _MarkdownTopLevelBlockWidgetState
    extends State<MarkdownTopLevelBlockWidget> {
  Widget? _cachedInnerBlock;
  Widget? _cachedPaddedBlock;
  MarkdownBlockRenderContext? _cachedRenderContext;
  double? _cachedBottomSpacing;
  MarkdownRenderEnvironment? _cachedEnvironment;
  BlockSpanHandle? _cachedSpanHandle;
  List<String>? _registeredHeadingSlugs;

  @override
  void initState() {
    super.initState();
    _registerWithController(widget.renderContext.blockController, widget.node);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.renderContext.environment == null) {
      _cachedInnerBlock = null;
      _cachedPaddedBlock = null;
    }
  }

  @override
  void didUpdateWidget(MarkdownTopLevelBlockWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool ctrlChanged = !identical(
      oldWidget.renderContext.blockController,
      widget.renderContext.blockController,
    );
    final bool blockIdChanged = oldWidget.node.blockId != widget.node.blockId;
    final bool headingChanged =
        _headingRegistrationChanged(oldWidget.node, widget.node) ||
        ((oldWidget.node is HeadingNode || widget.node is HeadingNode) &&
            oldWidget.renderContext.headingSlugStyle !=
                widget.renderContext.headingSlugStyle);
    if (ctrlChanged || blockIdChanged || headingChanged) {
      _unregisterFromController(
        oldWidget.renderContext.blockController,
        oldWidget.node,
      );
      _registerWithController(
        widget.renderContext.blockController,
        widget.node,
      );
    }
  }

  @override
  void dispose() {
    _cachedInnerBlock = null;
    _cachedPaddedBlock = null;
    _unregisterFromController(
      widget.renderContext.blockController,
      widget.node,
    );
    super.dispose();
  }

  void _registerWithController(
    MarkdownController? controller,
    MarkdownBlockNode node,
  ) {
    if (controller == null) {
      return;
    }
    controller.registerBlock(node.blockId, context);
    if (node is HeadingNode) {
      final List<String> slugs = headingAnchorSlugs(
        node,
        widget.renderContext.headingSlugStyle,
      );
      _registeredHeadingSlugs = slugs;
      for (final String slug in slugs) {
        if (slug.isNotEmpty) {
          controller.registerAnchor(slug, context);
        }
      }
    } else {
      _registeredHeadingSlugs = null;
    }
  }

  void _unregisterFromController(
    MarkdownController? controller,
    MarkdownBlockNode node,
  ) {
    if (controller == null) {
      _registeredHeadingSlugs = null;
      return;
    }
    controller.unregisterBlock(node.blockId, context);
    final List<String>? slugs = _registeredHeadingSlugs;
    if (slugs != null) {
      for (final String slug in slugs) {
        if (slug.isNotEmpty) {
          controller.unregisterAnchor(slug, context);
        }
      }
      _registeredHeadingSlugs = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownRenderEnvironment env =
        widget.renderContext.environment ??
        MarkdownRenderEnvironment.resolve(context);

    final bool innerValid =
        identical(widget.prebuiltInner, _cachedInnerBlock) &&
        widget.renderContext == _cachedRenderContext &&
        env == _cachedEnvironment;

    if (innerValid &&
        identical(widget.spanHandle, _cachedSpanHandle) &&
        _cachedPaddedBlock != null &&
        widget.bottomSpacing == _cachedBottomSpacing) {
      return _cachedPaddedBlock!;
    }

    final Widget blockWidget = widget.prebuiltInner;

    final BlockSpanHandle? spanHandle = widget.spanHandle;
    final Widget scopedBlock = spanHandle != null
        ? buildHandledMarkdownBlockScope(handle: spanHandle, child: blockWidget)
        : blockWidget;

    final Widget result = MarkdownRowPadding(
      padding: widget.bottomSpacing <= 0.0
          ? EdgeInsets.zero
          : EdgeInsets.only(bottom: widget.bottomSpacing),
      adaptive: widget.renderContext.adaptiveRowBoundaries,
      child: scopedBlock,
    );

    _cachedInnerBlock = blockWidget;
    _cachedPaddedBlock = result;
    _cachedRenderContext = widget.renderContext;
    _cachedBottomSpacing = widget.bottomSpacing;
    _cachedEnvironment = env;
    _cachedSpanHandle = spanHandle;
    return result;
  }
}

/// Layout facts one list shares across all of its item rows.
///
/// A virtualized list builds its items one at a time, so the facts
/// [_buildList] computes once per list are computed once per plan instead and
/// handed to every item through [buildMarkdownListItemRow].
final class MarkdownListRowPlan {
  MarkdownListRowPlan._({
    required this.env,
    required this.markerStyle,
    required this.orderedWidth,
    required this.markerGapBox,
    required this.sharedBullet,
    required this.sharedBulletSpan,
    required this.itemGap,
    required this.ordered,
    required this.tight,
    required this.start,
    required this.delimiter,
    required this.listDepth,
  });

  /// Computes the plan of [node] rendered with [renderContext].
  factory MarkdownListRowPlan.of(
    BuildContext context,
    ListNode node,
    MarkdownBlockRenderContext renderContext,
  ) {
    final MarkdownThemeData theme = renderContext.theme;
    final MarkdownListMetrics lm = theme.listMetrics;
    final MarkdownRenderEnvironment env =
        renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
    final TextStyle markerStyle = _listMarkerStyle(env, theme);
    final String? bullet = node.ordered
        ? null
        : _listBulletFor(renderContext.listDepth);
    return MarkdownListRowPlan._(
      env: env,
      markerStyle: markerStyle,
      orderedWidth: _listOrderedMarkerWidth(node, lm, env, theme),
      markerGapBox: _listMarkerGapBox(lm, theme),
      sharedBullet: bullet,
      sharedBulletSpan: bullet == null
          ? null
          : TextSpan(text: bullet, style: markerStyle),
      itemGap: _listItemGap(node, lm),
      ordered: node.ordered,
      tight: node.tight,
      start: node.start,
      delimiter: node.delimiter,
      listDepth: renderContext.listDepth,
    );
  }

  /// Environment the markers are resolved against.
  final MarkdownRenderEnvironment env;

  /// Text style of every marker.
  final TextStyle markerStyle;

  /// Width of the ordered-marker gutter, `0.0` for a bullet list.
  final double orderedWidth;

  /// Gap between marker and content.
  final SizedBox markerGapBox;

  /// Bullet glyph of an unordered list at this nesting depth.
  final String? sharedBullet;

  /// Span of [sharedBullet].
  final TextSpan? sharedBulletSpan;

  /// Vertical gap between consecutive items.
  final double itemGap;

  /// Whether the list is ordered.
  final bool ordered;

  /// Whether the list is tight.
  final bool tight;

  /// Number of the first item of an ordered list.
  final int start;

  /// Marker delimiter of the list.
  final String delimiter;

  /// Nesting depth of the list.
  final int listDepth;

  /// Whether [other] lays every item out exactly as this plan does.
  bool sameLayout(MarkdownListRowPlan other) =>
      env == other.env &&
      markerStyle == other.markerStyle &&
      orderedWidth == other.orderedWidth &&
      markerGapBox.width == other.markerGapBox.width &&
      sharedBullet == other.sharedBullet &&
      itemGap == other.itemGap &&
      ordered == other.ordered &&
      tight == other.tight &&
      start == other.start &&
      delimiter == other.delimiter &&
      listDepth == other.listDepth;
}

/// Builds item [index] of [list] with the layout facts of [plan], as
/// [_buildList] builds it inside the whole list.
Widget buildMarkdownListItemRow(
  BuildContext context,
  ListNode list,
  int index,
  MarkdownBlockRenderContext renderContext,
  MarkdownListRowPlan plan,
) {
  final ListItemNode item = list.items[index];
  MarkdownBlockRenderContext effectiveContext = renderContext;
  double? itemTriggerWidth;
  double? itemExpandedWidth;
  if (renderContext.nestedInsetMemo == null &&
      !renderContext.nestedInsetCheckedShallow &&
      _listHasPotentialContainer(item.children)) {
    final bool deep = _checkDeepNesting(
      item,
      fallbackOptions: renderContext.documentOptions,
    );
    if (deep) {
      final MarkdownThemeData theme = renderContext.theme;
      final MarkdownListMetrics lm = theme.listMetrics;
      final double ownInset =
          (item.isTaskItem
              ? lm.effectiveCheckboxSize(theme.fontSize)
              : (plan.ordered
                    ? plan.orderedWidth
                    : lm.effectiveUnorderedMarkerWidth(theme.fontSize))) +
          lm.effectiveMarkerGap(theme.fontSize);
      final Map<Object, double> memo = <Object, double>{};
      assert(() {
        debugNestedInsetPrePassCount++;
        return true;
      }());
      double maxChildInset = 0.0;
      for (int i = 0; i < item.children.length; i++) {
        final double childInset = populateNestedInsetMemo(
          item.children[i],
          theme,
          theme.fontSize,
          plan.env.textScaler,
          memo,
          fallbackOptions: renderContext.documentOptions,
        );
        if (childInset > maxChildInset) {
          maxChildInset = childInset;
        }
      }
      final double minContentW = theme.blockMetrics
          .effectiveMinNestedContentWidth(
            theme.fontSize,
            textScaler: plan.env.textScaler,
          );
      itemTriggerWidth = ownInset + minContentW;
      itemExpandedWidth = ownInset + maxChildInset + minContentW;
      effectiveContext = renderContext.withNestedInsetMemo(memo);
    } else {
      effectiveContext = renderContext.withShallowNestedSubtree();
    }
  }
  Widget built = _buildListItem(
    context,
    item,
    effectiveContext,
    ordered: plan.ordered,
    index: index,
    start: plan.start,
    delimiter: plan.delimiter,
    tight: plan.tight,
    childContextOverride: effectiveContext.copyWith(
      listDepth: effectiveContext.listDepth + 1,
    ),
    envOverride: plan.env,
    markerStyleOverride: plan.markerStyle,
    orderedMarkerWidth: plan.orderedWidth,
    markerGapBoxOverride: plan.markerGapBox,
    sharedBullet: plan.sharedBullet,
    sharedBulletSpan: plan.sharedBulletSpan,
  );
  if (itemTriggerWidth != null && itemExpandedWidth != null) {
    built = MarkdownHorizontalOverflowBox(
      textDirection: plan.env.textDirection,
      theme: effectiveContext.theme,
      showScrollbar: effectiveContext.renderOptions.horizontalScrollbar,
      triggerWidth: itemTriggerWidth,
      expandedChildWidth: itemExpandedWidth,
      child: built,
    );
  }
  return _wrapNestedBlockScope(effectiveContext, item, built);
}

/// Builds the sliver row of one list item, avoiding stateful wrapper overhead
/// when [MarkdownBlockRenderContext.blockController] is `null`.
Widget buildContainerItemWidget({
  required Key key,
  required ListNode list,
  required ListItemNode item,
  required int itemIndex,
  required MarkdownBlockRenderContext renderContext,
  required double bottomSpacing,
  required Widget prebuiltInner,
  BlockSpanHandle? spanHandle,
}) {
  if (renderContext.blockController != null) {
    return MarkdownContainerItemWidget(
      key: key,
      list: list,
      item: item,
      itemIndex: itemIndex,
      renderContext: renderContext,
      bottomSpacing: bottomSpacing,
      prebuiltInner: prebuiltInner,
      spanHandle: spanHandle,
    );
  }
  final Widget scopedInner = spanHandle != null
      ? buildHandledMarkdownBlockScope(handle: spanHandle, child: prebuiltInner)
      : prebuiltInner;
  return MarkdownRowPadding(
    key: key,
    padding: bottomSpacing <= 0.0
        ? EdgeInsets.zero
        : EdgeInsets.only(bottom: bottomSpacing),
    adaptive: renderContext.adaptiveRowBoundaries,
    child: scopedInner,
  );
}

/// Sliver row of one item of a virtualized list, registering the list's
/// [MarkdownBlockNode.blockId] and its own item position with
/// [MarkdownController] while mounted.
final class MarkdownContainerItemWidget extends StatefulWidget {
  /// Creates a [MarkdownContainerItemWidget].
  const MarkdownContainerItemWidget({
    super.key,
    required this.list,
    required this.item,
    required this.itemIndex,
    required this.renderContext,
    required this.bottomSpacing,
    required this.prebuiltInner,
    this.spanHandle,
  });

  /// List the item belongs to.
  final ListNode list;

  /// Item this row renders.
  final ListItemNode item;

  /// Zero-based index of [item] in [list].
  final int itemIndex;

  /// Shared rendering context.
  final MarkdownBlockRenderContext renderContext;

  /// Spacing applied after this row.
  final double bottomSpacing;

  /// Pre-built item widget reused across spacing edits.
  final Widget prebuiltInner;

  /// Optional handle backing the list's [MarkdownBlockScope].
  final BlockSpanHandle? spanHandle;

  @override
  State<MarkdownContainerItemWidget> createState() =>
      _MarkdownContainerItemWidgetState();
}

final class _MarkdownContainerItemWidgetState
    extends State<MarkdownContainerItemWidget> {
  Widget? _cachedInner;
  Widget? _cachedPadded;
  MarkdownBlockRenderContext? _cachedRenderContext;
  double? _cachedBottomSpacing;
  BlockSpanHandle? _cachedSpanHandle;

  @override
  void initState() {
    super.initState();
    _register(widget.renderContext.blockController, widget);
  }

  @override
  void didUpdateWidget(MarkdownContainerItemWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
          oldWidget.renderContext.blockController,
          widget.renderContext.blockController,
        ) ||
        oldWidget.list.blockId != widget.list.blockId ||
        oldWidget.item.blockId != widget.item.blockId ||
        oldWidget.itemIndex != widget.itemIndex) {
      _unregister(oldWidget.renderContext.blockController, oldWidget);
      _register(widget.renderContext.blockController, widget);
    }
  }

  @override
  void dispose() {
    _cachedInner = null;
    _cachedPadded = null;
    _unregister(widget.renderContext.blockController, widget);
    super.dispose();
  }

  void _register(
    MarkdownController? controller,
    MarkdownContainerItemWidget w,
  ) {
    if (controller == null) {
      return;
    }
    controller.registerBlock(w.list.blockId, context);
    registerControllerContainerItem(
      controller,
      w.list.blockId,
      w.item.blockId,
      w.itemIndex,
      context,
    );
  }

  void _unregister(
    MarkdownController? controller,
    MarkdownContainerItemWidget w,
  ) {
    if (controller == null) {
      return;
    }
    unregisterControllerContainerItem(controller, context);
    controller.unregisterBlock(w.list.blockId, context);
  }

  @override
  Widget build(BuildContext context) {
    final Widget? cached = _cachedPadded;
    if (cached != null &&
        identical(widget.prebuiltInner, _cachedInner) &&
        widget.renderContext == _cachedRenderContext &&
        identical(widget.spanHandle, _cachedSpanHandle) &&
        widget.bottomSpacing == _cachedBottomSpacing) {
      return cached;
    }
    final BlockSpanHandle? spanHandle = widget.spanHandle;
    final Widget scoped = spanHandle != null
        ? buildHandledMarkdownBlockScope(
            handle: spanHandle,
            child: widget.prebuiltInner,
          )
        : widget.prebuiltInner;
    final Widget result = MarkdownRowPadding(
      padding: widget.bottomSpacing <= 0.0
          ? EdgeInsets.zero
          : EdgeInsets.only(bottom: widget.bottomSpacing),
      adaptive: widget.renderContext.adaptiveRowBoundaries,
      child: scoped,
    );
    _cachedInner = widget.prebuiltInner;
    _cachedPadded = result;
    _cachedRenderContext = widget.renderContext;
    _cachedBottomSpacing = widget.bottomSpacing;
    _cachedSpanHandle = spanHandle;
    return result;
  }
}

const EdgeInsets _defaultBlockQuoteFastPaddingLtr = EdgeInsets.fromLTRB(
  18.0,
  10.0,
  12.0,
  10.0,
);
const EdgeInsets _defaultBlockQuoteFastPaddingRtl = EdgeInsets.fromLTRB(
  12.0,
  10.0,
  18.0,
  10.0,
);
const EdgeInsetsDirectional _defaultBlockQuoteContainerPadding =
    EdgeInsetsDirectional.fromSTEB(14.0, 10.0, 12.0, 10.0);
const EdgeInsetsDirectional _defaultAlertPadding =
    EdgeInsetsDirectional.fromSTEB(14.0, 10.0, 14.0, 12.0);
const BorderRadiusDirectional _defaultAlertBorderRadius =
    BorderRadiusDirectional.only(
      topEnd: Radius.circular(8.0),
      bottomEnd: Radius.circular(8.0),
    );
const EdgeInsets _defaultTableCellPadding = EdgeInsets.symmetric(
  horizontal: 12.0,
  vertical: 8.0,
);
const BoxConstraints _defaultTableCellConstraints = BoxConstraints(
  minWidth: 24.0,
  maxWidth: 420.0,
);
const BorderRadius _defaultTableBorderRadius = BorderRadius.all(
  Radius.circular(6.0),
);
const EdgeInsetsDirectional _defaultDefinitionIndent =
    EdgeInsetsDirectional.only(start: 16.0, top: 4.0);
const EdgeInsetsDirectional _defaultDefinitionContentPadding =
    EdgeInsetsDirectional.only(start: 10.0);
const EdgeInsetsDirectional _defaultFirstBacklinkPadding =
    EdgeInsetsDirectional.only(start: 5.0);
const EdgeInsetsDirectional _defaultRepeatBacklinkPadding =
    EdgeInsetsDirectional.only(start: 6.0);

/// Whether a widget built from [builtFrom] can stand for [node]: the same
/// block with identical content, built in the same context ([sameContext]:
/// selection registrar, span root and anchors) with the same caller facts
/// ([sameFacts]: list plan, item index), and either the same node or one
/// that no consumer builder reads the span of while building
/// ([readsSpanWhileBuilding]).
///
/// The one rule behind every widget a host hands back instead of building
/// it again: a top-level row, an item row of a list built item by item, and
/// a block nested in either. Each caller says how it knows the context and
/// the facts are the same.
bool reusableBuiltBlock({
  required MarkdownBlockNode builtFrom,
  required MarkdownBlockNode node,
  required bool sameContext,
  required bool sameFacts,
  required bool readsSpanWhileBuilding,
}) =>
    identical(builtFrom.contentIdentity, node.contentIdentity) &&
    builtFrom.blockId == node.blockId &&
    sameContext &&
    sameFacts &&
    (identical(builtFrom, node) || !readsSpanWhileBuilding);

/// A block built inside another block while its row was rebuilt.
final class _NestedBuilt {
  _NestedBuilt(this.node, this.context, this.facts, this.widget);

  final MarkdownBlockNode node;
  final MarkdownBlockRenderContext context;
  final Object? facts;
  final Widget widget;
}

/// The nested blocks of the row being rebuilt: what its last rebuild made,
/// and what this one makes.
final class _NestedBuildScope {
  _NestedBuildScope(this.previous);

  final Map<String, _NestedBuilt>? previous;
  final Map<String, _NestedBuilt> built = <String, _NestedBuilt>{};
}

_NestedBuildScope? _activeNestedScope;

/// The nested blocks of the row a host rebuilt last for a content change,
/// so that the next rebuild of that row hands back every nested block whose
/// content, context and facts are unchanged instead of building it again.
///
/// A row's first build records nothing; one slot holds one row, so memory
/// is bounded by the largest row edited last.
final class NestedReuseSlot {
  String? _rowId;
  Map<String, _NestedBuilt>? _built;

  /// Runs [build] for the row [rowId], whose content changed.
  T rebuild<T>(String rowId, T Function() build) {
    final _NestedBuildScope scope = _NestedBuildScope(
      rowId == _rowId ? _built : null,
    );
    final _NestedBuildScope? outer = _activeNestedScope;
    _activeNestedScope = scope;
    try {
      return build();
    } finally {
      _activeNestedScope = outer;
      _rowId = rowId;
      _built = scope.built;
    }
  }

  /// Forgets the recorded row.
  void clear() {
    _rowId = null;
    _built = null;
  }
}

/// The gate for a block built inside another block while its row is
/// rebuilt: the widget [node] was built into at the row's last rebuild when
/// [reusableBuiltBlock] holds, else [build]'s result; outside a rebuild,
/// [build]'s result.
Widget _buildNestedBlock(
  MarkdownBlockRenderContext renderContext,
  MarkdownBlockNode node,
  Object? facts,
  Widget Function() build,
) {
  final _NestedBuildScope? scope = _activeNestedScope;
  if (scope == null) {
    return build();
  }
  final _NestedBuilt? previous = scope.previous?[node.blockId];
  final Widget widget =
      previous != null &&
          reusableBuiltBlock(
            builtFrom: previous.node,
            node: node,
            sameContext:
                identical(previous.context, renderContext) ||
                previous.context == renderContext,
            sameFacts: previous.facts == facts,
            readsSpanWhileBuilding:
                !identical(previous.node, node) &&
                blockUsesConsumerPositionBuilder(node, renderContext.delegates),
          )
      ? previous.widget
      : build();
  scope.built[node.blockId] = _NestedBuilt(node, renderContext, facts, widget);
  return widget;
}

/// The one gate every block built inside another block passes: the anchor
/// and the span scope that [MarkdownBlockRenderContext.nestedBlockWrap] asks
/// for, or [built] itself.
///
/// [key], when given, goes on the outermost widget, which is [built] itself
/// when nothing wraps it.
Widget _wrapNestedBlockScope(
  MarkdownBlockRenderContext renderContext,
  MarkdownBlockNode node,
  Widget built, {
  Key? key,
}) {
  final int wrap = renderContext.nestedBlockWrap;
  if (wrap == 0) {
    return built;
  }
  Widget result = built;
  if (wrap & 2 != 0) {
    result = MarkdownBlockAnchor(
      key: wrap & 1 == 0 ? key : null,
      registry: renderContext.blockAnchors!,
      blockId: node.blockId,
      child: result,
    );
  }
  if (wrap & 1 != 0) {
    result = buildHandledMarkdownBlockScope(
      key: key,
      handle: renderContext.spanRoot!.childHandleFor(node.blockId, node.span),
      child: result,
    );
  }
  return result;
}

/// Builds a native Flutter widget for any [MarkdownBlockNode].
Widget buildMarkdownBlockWidget(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  bool isTopLevel = false,
}) {
  final MarkdownThemeData theme = renderContext.theme;

  final Widget built;
  switch (node) {
    case FrontmatterNode():
      final MarkdownFrontmatterBuilder? frontmatterBuilder =
          renderContext.delegates.frontmatterBuilder;
      built = frontmatterBuilder != null
          ? frontmatterBuilder(context, node)
          : _buildFrontmatterCard(node, theme);
    case HeadingNode():
      built = _buildHeading(
        context,
        node,
        renderContext,
        isTopLevel: isTopLevel,
      );
    case ParagraphNode():
      built = _buildParagraph(context, node, renderContext);
    case CodeBlockNode():
      built = _buildCodeBlock(context, node, renderContext);
    case BlockQuoteNode():
      built = _buildBlockQuote(context, node, renderContext);
    case AlertNode():
      built = _buildAlert(context, node, renderContext);
    case ListNode():
      built = _buildList(context, node, renderContext);
    case ListItemNode():
      built = _buildListItem(
        context,
        node,
        renderContext,
        ordered: false,
        index: 0,
        start: 1,
        delimiter: '-',
        tight: false,
      );
    case TableNode():
      built = _buildTable(context, node, renderContext);
    case ThematicBreakNode():
      final MarkdownBlockMetrics bm = theme.blockMetrics;
      built = Padding(
        padding: bm.thematicBreakVerticalPadding == 8.0
            ? const EdgeInsets.symmetric(vertical: 8.0)
            : EdgeInsets.symmetric(vertical: bm.thematicBreakVerticalPadding),
        child: ColoredBox(
          color: theme.border,
          child: bm.thematicBreakThickness == 1.0
              ? const SizedBox(width: double.infinity, height: 1.0)
              : SizedBox(
                  width: double.infinity,
                  height: bm.thematicBreakThickness,
                ),
        ),
      );
    case HtmlBlockNode():
      built = _buildHtmlBlockFallback(
        context,
        node,
        renderContext,
        emitTopLevelSemantics: isTopLevel,
      );
    case DetailsBlockNode():
      built = _MarkdownDetailsBlock(
        key: ValueKey<String>('details-${node.blockId}'),
        node: node,
        renderContext: renderContext,
      );
    case AlignedBlockNode():
      built = _buildAlignedBlock(context, node, renderContext);
    case FigureBlockNode():
      built = _buildFigureBlock(context, node, renderContext);
    case MathBlockNode():
      built = _buildMathBlock(context, node, renderContext);
    case DefinitionListNode():
      built = _buildDefinitionList(context, node, renderContext);
    case FootnoteDefinitionNode():
      built = _buildFootnoteDefinition(context, node, renderContext);
    case FootnoteSectionNode():
      built = _buildFootnoteSection(context, node, renderContext);
  }
  if (isTopLevel) {
    return built;
  }
  return _wrapNestedBlockScope(renderContext, node, built);
}

/// Count of single-pass nested container inset pre-passes executed in debug
/// builds.
@visibleForTesting
int debugNestedInsetPrePassCount = 0;

/// Count of recursive deep-nesting structural walks executed in debug builds.
@visibleForTesting
int debugDeepNestingCheckCount = 0;

/// Count of [isVisuallyEmptyBlock] evaluations executed in debug builds.
@visibleForTesting
int debugVisuallyEmptyCheckCount = 0;

final Expando<
  ({String blockId, MarkdownOptions options, ResolvedHtmlFragment fragment})
>
_syntheticHtmlFragmentExpando =
    Expando<
      ({String blockId, MarkdownOptions options, ResolvedHtmlFragment fragment})
    >();

/// Resolves the HTML fragment for [node], taking its resolution options from
/// [htmlBlockResolutionOptions] with [fallbackOptions] and keeping a per-node
/// memo when [node] was constructed manually with non-default options.
ResolvedHtmlFragment resolveHtmlBlockForRender(
  HtmlBlockNode node, {
  MarkdownOptions? fallbackOptions,
}) {
  if (rawPreResolvedHtmlFragment(node) != null ||
      rawHtmlBlockOptions(node) != null) {
    return resolveHtmlBlockFragment(node);
  }
  final MarkdownOptions effectiveOptions = htmlBlockResolutionOptions(
    node,
    fallbackOptions ?? const MarkdownOptions(),
  );
  if (effectiveOptions == const MarkdownOptions()) {
    return resolveHtmlBlockFragment(node);
  }
  final Object key = node.contentIdentity;
  ({String blockId, MarkdownOptions options, ResolvedHtmlFragment fragment})?
  cached;
  try {
    cached = _syntheticHtmlFragmentExpando[key];
  } on ArgumentError {
    cached = null;
  }
  if (cached != null &&
      cached.blockId == node.blockId &&
      cached.options == effectiveOptions) {
    return cached.fragment;
  }
  final ResolvedHtmlFragment parsed = parseHtmlBlockFragment(
    node.literal,
    parentBlockId: node.blockId,
    options: effectiveOptions,
  );
  try {
    _syntheticHtmlFragmentExpando[key] = (
      blockId: node.blockId,
      options: effectiveOptions,
      fragment: parsed,
    );
  } on ArgumentError {
    // Compile-time const HtmlBlockNode instances cannot host Expando values on
    // all Dart runtimes; skip caching gracefully.
  }
  return parsed;
}

bool _canBeVisuallyEmpty(MarkdownBlockNode block, bool showFrontmatter) =>
    block is HtmlBlockNode || (!showFrontmatter && block is FrontmatterNode);

/// Returns whether [block] renders no visible content (for example a hidden
/// [FrontmatterNode] or an [HtmlBlockNode] whose resolved fragment has no
/// entries, blocks, or fallback plain text).
bool isVisuallyEmptyBlock(
  MarkdownBlockNode block, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  assert(() {
    debugVisuallyEmptyCheckCount++;
    return true;
  }());
  if (block is FrontmatterNode) {
    return !showFrontmatter;
  }
  if (block is HtmlBlockNode) {
    final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
      block,
      fallbackOptions: fallbackOptions,
    );
    return fragment.entries == null &&
        fragment.blocks.isEmpty &&
        fragment.fallbackPlainText.isEmpty;
  }
  return false;
}

/// Returns the index of the last block in [blocks] that is not visually empty,
/// or `-1` when every block in [blocks] is visually empty.
///
/// Scans backwards from the end so documents whose final block is visible
/// finish in a single check.
int findLastVisibleBlockIndex(
  List<MarkdownBlockNode> blocks, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  for (int i = blocks.length - 1; i >= 0; i--) {
    final MarkdownBlockNode block = blocks[i];
    if (!_canBeVisuallyEmpty(block, showFrontmatter) ||
        !isVisuallyEmptyBlock(
          block,
          showFrontmatter: showFrontmatter,
          fallbackOptions: fallbackOptions,
        )) {
      return i;
    }
  }
  return -1;
}

/// Returns whether the top-level block at [index] of [blocks] receives bottom
/// block spacing, using a precomputed [lastVisibleIndex] from
/// [findLastVisibleBlockIndex] in `O(1)` time.
bool blockIndexHasBottomSpacing(
  List<MarkdownBlockNode> blocks,
  int index, {
  required int lastVisibleIndex,
  required bool showFrontmatter,
  required bool trailingSpacing,
  MarkdownOptions? fallbackOptions,
}) {
  if (!trailingSpacing && index >= lastVisibleIndex) {
    return false;
  }
  final MarkdownBlockNode block = blocks[index];
  if (!_canBeVisuallyEmpty(block, showFrontmatter)) {
    return true;
  }
  return !isVisuallyEmptyBlock(
    block,
    showFrontmatter: showFrontmatter,
    fallbackOptions: fallbackOptions,
  );
}

/// Returns whether the top-level block at [index] of [blocks] receives bottom
/// block spacing.
///
/// Visually empty blocks receive no bottom spacing, and a visible block
/// receives bottom spacing when [trailingSpacing] is `true` or at least one
/// subsequent block in [blocks] is not visually empty.
bool listIndexHasBottomSpacing(
  List<MarkdownBlockNode> blocks,
  int index, {
  required bool showFrontmatter,
  required bool trailingSpacing,
  MarkdownOptions? fallbackOptions,
}) {
  final MarkdownBlockNode current = blocks[index];
  if (_canBeVisuallyEmpty(current, showFrontmatter) &&
      isVisuallyEmptyBlock(
        current,
        showFrontmatter: showFrontmatter,
        fallbackOptions: fallbackOptions,
      )) {
    return false;
  }
  if (trailingSpacing) {
    return true;
  }
  for (int j = index + 1; j < blocks.length; j++) {
    final MarkdownBlockNode next = blocks[j];
    if (!_canBeVisuallyEmpty(next, showFrontmatter) ||
        !isVisuallyEmptyBlock(
          next,
          showFrontmatter: showFrontmatter,
          fallbackOptions: fallbackOptions,
        )) {
      return true;
    }
  }
  return false;
}

bool _isPotentialNestedContainer(MarkdownBlockNode node) =>
    node is! ParagraphNode &&
    node is! HeadingNode &&
    node is! CodeBlockNode &&
    node is! TableNode &&
    node is! ThematicBreakNode &&
    node is! MathBlockNode &&
    node is! FrontmatterNode;

bool _listHasPotentialContainer(List<MarkdownBlockNode> blocks) {
  for (int i = 0; i < blocks.length; i++) {
    if (_isPotentialNestedContainer(blocks[i])) {
      return true;
    }
  }
  return false;
}

bool _containerHasPotentialChildContainer(MarkdownBlockNode node) {
  switch (node) {
    case BlockQuoteNode():
      return _listHasPotentialContainer(node.children);
    case AlertNode():
      return _listHasPotentialContainer(node.children);
    case ListNode():
      for (int i = 0; i < node.items.length; i++) {
        if (_listHasPotentialContainer(node.items[i].children)) {
          return true;
        }
      }
      return false;
    case ListItemNode():
      return _listHasPotentialContainer(node.children);
    case DefinitionListNode():
      for (int g = 0; g < node.groups.length; g++) {
        final List<List<MarkdownBlockNode>> defs = node.groups[g].definitions;
        for (int d = 0; d < defs.length; d++) {
          if (_listHasPotentialContainer(defs[d])) {
            return true;
          }
        }
      }
      return false;
    case DetailsBlockNode():
    case AlignedBlockNode():
    case FigureBlockNode():
    case HtmlBlockNode():
    case FootnoteSectionNode():
    case FootnoteDefinitionNode():
      return true;
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case TableNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return false;
  }
}

final Expando<({MarkdownOptions? options, bool deep})> _deepNestingExpando =
    Expando<({MarkdownOptions? options, bool deep})>();

bool _checkDeepNesting(
  MarkdownBlockNode node, {
  MarkdownOptions? fallbackOptions,
}) {
  final Object key = node.contentIdentity;
  ({MarkdownOptions? options, bool deep})? cached;
  try {
    cached = _deepNestingExpando[key];
  } on ArgumentError {
    cached = null;
  }
  if (cached != null && cached.options == fallbackOptions) {
    return cached.deep;
  }
  assert(() {
    debugDeepNestingCheckCount++;
    return true;
  }());
  final bool deep = _hasDeepNesting(node, fallbackOptions: fallbackOptions);
  try {
    _deepNestingExpando[key] = (options: fallbackOptions, deep: deep);
  } on ArgumentError {
    // Compile-time const nodes cannot host Expando values on all runtimes.
  }
  return deep;
}

bool _hasDeepNesting(
  MarkdownBlockNode node, {
  int remaining = 2,
  MarkdownOptions? fallbackOptions,
}) {
  switch (node) {
    case BlockQuoteNode():
      if (remaining <= 0) {
        return true;
      }
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining - 1,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case AlertNode():
      if (remaining <= 0) {
        return true;
      }
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining - 1,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case ListNode():
      if (remaining <= 0) {
        return true;
      }
      for (int i = 0; i < node.items.length; i++) {
        final List<MarkdownBlockNode> children = node.items[i].children;
        for (int j = 0; j < children.length; j++) {
          if (_hasDeepNesting(
            children[j],
            remaining: remaining - 1,
            fallbackOptions: fallbackOptions,
          )) {
            return true;
          }
        }
      }
      return false;
    case ListItemNode():
      if (remaining <= 0) {
        return true;
      }
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining - 1,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case DefinitionListNode():
      if (remaining <= 0) {
        return true;
      }
      for (int g = 0; g < node.groups.length; g++) {
        final List<List<MarkdownBlockNode>> defs = node.groups[g].definitions;
        for (int d = 0; d < defs.length; d++) {
          final List<MarkdownBlockNode> children = defs[d];
          for (int j = 0; j < children.length; j++) {
            if (_hasDeepNesting(
              children[j],
              remaining: remaining - 1,
              fallbackOptions: fallbackOptions,
            )) {
              return true;
            }
          }
        }
      }
      return false;
    case DetailsBlockNode():
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case AlignedBlockNode():
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case FigureBlockNode():
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case HtmlBlockNode():
      final List<MarkdownBlockNode> resolved = resolveHtmlBlockForRender(
        node,
        fallbackOptions: fallbackOptions,
      ).blocks;
      for (int i = 0; i < resolved.length; i++) {
        if (_hasDeepNesting(
          resolved[i],
          remaining: remaining,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case FootnoteSectionNode():
      for (int i = 0; i < node.definitions.length; i++) {
        if (_hasDeepNesting(
          node.definitions[i],
          remaining: remaining,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case FootnoteDefinitionNode():
      for (int i = 0; i < node.children.length; i++) {
        if (_hasDeepNesting(
          node.children[i],
          remaining: remaining,
          fallbackOptions: fallbackOptions,
        )) {
          return true;
        }
      }
      return false;
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case TableNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return false;
  }
}

double _listOwnInset(
  ListNode node,
  MarkdownThemeData theme,
  double fontSize,
  TextScaler textScaler,
) {
  final MarkdownListMetrics lm = theme.listMetrics;
  final double gap = lm.effectiveMarkerGap(fontSize);
  final double regularWidth = node.ordered
      ? lm.orderedMarkerWidth(
          start: node.start,
          itemCount: node.items.length,
          delimiterLength: node.delimiter.length,
          fontSize: fontSize,
          textScaler: textScaler,
        )
      : lm.effectiveUnorderedMarkerWidth(fontSize);
  double maxMarker = 0.0;
  double? checkboxWidth;
  for (int i = 0; i < node.items.length; i++) {
    if (node.items[i].isTaskItem) {
      checkboxWidth ??= lm.effectiveCheckboxSize(fontSize);
      if (checkboxWidth > maxMarker) {
        maxMarker = checkboxWidth;
      }
    } else if (regularWidth > maxMarker) {
      maxMarker = regularWidth;
    }
  }
  return (maxMarker > 0.0 ? maxMarker : regularWidth) + gap;
}

/// Own horizontal inset (borders, padding, and gutter) consumed by [node] at
/// its own nesting level.
double containerOwnHorizontalInset(
  MarkdownBlockNode node,
  MarkdownThemeData theme,
  double fontSize,
  TextScaler textScaler,
) {
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  return switch (node) {
    BlockQuoteNode() =>
      bm.blockquoteBorderWidth +
          bm.blockquotePaddingStart +
          bm.blockquotePaddingEnd,
    AlertNode() =>
      bm.alertBorderWidth + bm.alertPaddingStart + bm.alertPaddingEnd,
    ListNode() => _listOwnInset(node, theme, fontSize, textScaler),
    DefinitionListNode() =>
      bm.definitionIndent +
          bm.definitionBarWidth +
          bm.definitionContentPaddingStart,
    DetailsBlockNode() =>
      chrome.cardBorderWidth * 2.0 + chrome.detailsBodyPadding * 2.0,
    FigureBlockNode() =>
      chrome.cardBorderWidth * 2.0 + chrome.figurePadding * 2.0,
    FootnoteDefinitionNode() => bm.footnoteGutterWidth + bm.footnoteGutterGap,
    _ => 0.0,
  };
}

/// Computes and memoizes the deepest total horizontal nesting inset from [node]
/// down to any leaf block in one bottom-up pass.
double populateNestedInsetMemo(
  MarkdownBlockNode node,
  MarkdownThemeData theme,
  double fontSize,
  TextScaler textScaler,
  Map<Object, double> memo, {
  MarkdownOptions? fallbackOptions,
}) {
  final double? existing = memo[node.contentIdentity];
  if (existing != null) {
    return existing;
  }
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final double total;
  switch (node) {
    case BlockQuoteNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = own + childMax;
    case AlertNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = own + childMax;
    case ListNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      double childMax = 0.0;
      for (int i = 0; i < node.items.length; i++) {
        final List<MarkdownBlockNode> children = node.items[i].children;
        for (int j = 0; j < children.length; j++) {
          final double c = populateNestedInsetMemo(
            children[j],
            theme,
            fontSize,
            textScaler,
            memo,
            fallbackOptions: fallbackOptions,
          );
          if (c > childMax) {
            childMax = c;
          }
        }
      }
      total = own + childMax;
    case ListItemNode():
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = childMax;
    case DefinitionListNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      double childMax = 0.0;
      for (int g = 0; g < node.groups.length; g++) {
        final List<List<MarkdownBlockNode>> defs = node.groups[g].definitions;
        for (int d = 0; d < defs.length; d++) {
          final List<MarkdownBlockNode> children = defs[d];
          for (int j = 0; j < children.length; j++) {
            final double c = populateNestedInsetMemo(
              children[j],
              theme,
              fontSize,
              textScaler,
              memo,
              fallbackOptions: fallbackOptions,
            );
            if (c > childMax) {
              childMax = c;
            }
          }
        }
      }
      total = own + childMax;
    case DetailsBlockNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = own + childMax;
    case AlignedBlockNode():
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = childMax;
    case FigureBlockNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = own + childMax;
    case HtmlBlockNode():
      final List<MarkdownBlockNode> resolved = resolveHtmlBlockForRender(
        node,
        fallbackOptions: fallbackOptions,
      ).blocks;
      double childMax = 0.0;
      for (int i = 0; i < resolved.length; i++) {
        final double c = populateNestedInsetMemo(
          resolved[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = childMax;
    case FootnoteSectionNode():
      double childMax = 0.0;
      for (int i = 0; i < node.definitions.length; i++) {
        final double c = populateNestedInsetMemo(
          node.definitions[i],
          theme,
          fontSize,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = childMax;
    case FootnoteDefinitionNode():
      final double own = containerOwnHorizontalInset(
        node,
        theme,
        fontSize,
        textScaler,
      );
      final double noteFont = fontSize * bm.footnoteFontScale;
      double childMax = 0.0;
      for (int i = 0; i < node.children.length; i++) {
        final double c = populateNestedInsetMemo(
          node.children[i],
          theme,
          noteFont,
          textScaler,
          memo,
          fallbackOptions: fallbackOptions,
        );
        if (c > childMax) {
          childMax = c;
        }
      }
      total = own + childMax;
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case TableNode():
    case ThematicBreakNode():
    case MathBlockNode():
      total = 0.0;
  }
  memo[node.contentIdentity] = total;
  return total;
}

/// Computes the horizontal-overflow activation threshold and expanded child
/// width for a nested container node.
({double triggerWidth, double expandedChildWidth})
nestedContainerOverflowThresholds({
  required double ownInset,
  required double totalInset,
  required MarkdownThemeData theme,
  required TextScaler textScaler,
}) {
  final double minContentW = theme.blockMetrics.effectiveMinNestedContentWidth(
    theme.fontSize,
    textScaler: textScaler,
  );
  return (
    triggerWidth: ownInset + minContentW,
    expandedChildWidth: math.max(ownInset, totalInset) + minContentW,
  );
}

/// Resolves nested-container horizontal overflow activation and finite layout
/// width for direct canvas renderers using the same threshold and inset rules
/// as widget mode.
({bool overflows, double layoutWidth, Map<Object, double>? memo})
resolveCanvasNestedContainerOverflow({
  required MarkdownBlockNode node,
  required double availableWidth,
  required MarkdownThemeData theme,
  required TextScaler textScaler,
  required bool insideContainerHScroll,
  Map<Object, double>? nestedInsetMemo,
}) {
  if (insideContainerHScroll) {
    return (
      overflows: false,
      layoutWidth: availableWidth,
      memo: nestedInsetMemo,
    );
  }
  final double ownInset = containerOwnHorizontalInset(
    node,
    theme,
    theme.fontSize,
    textScaler,
  );
  final double minContentW = theme.blockMetrics.effectiveMinNestedContentWidth(
    theme.fontSize,
    textScaler: textScaler,
  );
  if (availableWidth + precisionErrorTolerance >= ownInset + minContentW) {
    return (
      overflows: false,
      layoutWidth: availableWidth,
      memo: nestedInsetMemo,
    );
  }
  final Map<Object, double> memo = nestedInsetMemo ?? <Object, double>{};
  final double totalInset = populateNestedInsetMemo(
    node,
    theme,
    theme.fontSize,
    textScaler,
    memo,
  );
  final ({double triggerWidth, double expandedChildWidth}) thresholds =
      nestedContainerOverflowThresholds(
        ownInset: ownInset,
        totalInset: totalInset,
        theme: theme,
        textScaler: textScaler,
      );
  final ({bool overflows, double layoutWidth}) resolved =
      resolveNestedContainerOverflowWidth(
        availableWidth: availableWidth,
        triggerWidth: thresholds.triggerWidth,
        expandedChildWidth: thresholds.expandedChildWidth,
      );
  return (
    overflows: resolved.overflows,
    layoutWidth: resolved.layoutWidth,
    memo: memo,
  );
}

MarkdownBlockRenderContext _ensureNestedInsetContext(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  MarkdownRenderEnvironment? env,
}) {
  if (renderContext.nestedInsetMemo != null ||
      renderContext.nestedInsetCheckedShallow) {
    return renderContext;
  }
  if (!_containerHasPotentialChildContainer(node)) {
    return renderContext;
  }
  if (!_checkDeepNesting(
    node,
    fallbackOptions: renderContext.documentOptions,
  )) {
    return renderContext.withShallowNestedSubtree();
  }
  final MarkdownRenderEnvironment resolvedEnv =
      env ??
      renderContext.environment ??
      MarkdownRenderEnvironment.resolve(context);
  final Map<Object, double> memo = <Object, double>{};
  assert(() {
    debugNestedInsetPrePassCount++;
    return true;
  }());
  populateNestedInsetMemo(
    node,
    renderContext.theme,
    renderContext.theme.fontSize,
    resolvedEnv.textScaler,
    memo,
    fallbackOptions: renderContext.documentOptions,
  );
  return renderContext.withNestedInsetMemo(memo);
}

Widget _maybeWrapNestedContainerOverflow(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  required double ownInset,
  MarkdownRenderEnvironment? env,
  required Widget child,
}) {
  final Map<Object, double>? memo = renderContext.nestedInsetMemo;
  if (memo == null) {
    return child;
  }
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownRenderEnvironment resolvedEnv =
      env ??
      renderContext.environment ??
      MarkdownRenderEnvironment.resolve(context);
  final double totalInset =
      memo[node.contentIdentity] ??
      populateNestedInsetMemo(
        node,
        theme,
        theme.fontSize,
        resolvedEnv.textScaler,
        memo,
        fallbackOptions: renderContext.documentOptions,
      );
  final ({double triggerWidth, double expandedChildWidth}) thresholds =
      nestedContainerOverflowThresholds(
        ownInset: ownInset,
        totalInset: totalInset,
        theme: theme,
        textScaler: resolvedEnv.textScaler,
      );
  return MarkdownHorizontalOverflowBox(
    textDirection: resolvedEnv.textDirection,
    theme: theme,
    showScrollbar: renderContext.renderOptions.horizontalScrollbar,
    triggerWidth: thresholds.triggerWidth,
    expandedChildWidth: thresholds.expandedChildWidth,
    child: child,
  );
}

Widget _buildBlockColumn(
  BuildContext context,
  List<MarkdownBlockNode> blocks,
  MarkdownBlockRenderContext renderContext, {
  double? spacing,
  CrossAxisAlignment crossAxisAlignment = CrossAxisAlignment.stretch,
  TextDirection? textDirection,
}) {
  if (blocks.isEmpty) {
    return const SizedBox.shrink();
  }
  if (blocks.length == 1 && textDirection == null) {
    return _buildNestedBlock(
      renderContext,
      blocks.first,
      null,
      () => buildMarkdownBlockWidget(context, blocks.first, renderContext),
    );
  }
  final double gap =
      spacing ??
      renderContext.theme.blockSpacing *
          renderContext.theme.blockMetrics.nestedBlockSpacingFactor;
  final MarkdownOptions? fallbackOptions = renderContext.documentOptions;
  bool hasEmpty = false;
  int firstVisibleBlockIndex = -1;
  int lastVisibleBlockIndex = -1;
  List<bool>? emptyFlags;
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode block = blocks[i];
    final bool empty =
        _canBeVisuallyEmpty(block, false) &&
        isVisuallyEmptyBlock(
          block,
          showFrontmatter: false,
          fallbackOptions: fallbackOptions,
        );
    if (empty) {
      hasEmpty = true;
      emptyFlags ??= List<bool>.filled(blocks.length, false);
      emptyFlags[i] = true;
    } else {
      if (firstVisibleBlockIndex < 0) {
        firstVisibleBlockIndex = i;
      }
      lastVisibleBlockIndex = i;
    }
  }
  if (!hasEmpty) {
    return FirstChildBaselineColumn(
      crossAxisAlignment: crossAxisAlignment,
      textDirection: textDirection,
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: <Widget>[
        for (int i = 0; i < blocks.length; i++)
          KeyedSubtree(
            key: ValueKey<String>(blocks[i].blockId),
            child: _buildNestedBlock(
              renderContext,
              blocks[i],
              null,
              () => buildMarkdownBlockWidget(context, blocks[i], renderContext),
            ),
          ),
      ],
    );
  }
  final List<Widget> children = <Widget>[];
  int firstBaselineChildIndex = 0;
  for (int i = 0; i < blocks.length; i++) {
    if (i == firstVisibleBlockIndex) {
      firstBaselineChildIndex = children.length;
    }
    children.add(
      KeyedSubtree(
        key: ValueKey<String>(blocks[i].blockId),
        child: _buildNestedBlock(
          renderContext,
          blocks[i],
          null,
          () => buildMarkdownBlockWidget(context, blocks[i], renderContext),
        ),
      ),
    );
    if (gap > 0.0 && i < lastVisibleBlockIndex && !emptyFlags![i]) {
      children.add(SizedBox(height: gap));
    }
  }
  return FirstChildBaselineColumn(
    crossAxisAlignment: crossAxisAlignment,
    textDirection: textDirection,
    mainAxisSize: MainAxisSize.min,
    firstBaselineChildIndex: firstBaselineChildIndex,
    children: children,
  );
}

Widget _buildFrontmatterCard(FrontmatterNode node, MarkdownThemeData theme) {
  final Map<String, Object?> entries = node.entries;
  final String formatLabel = node.format.toUpperCase();
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;

  return Semantics(
    container: true,
    label: '$formatLabel frontmatter metadata',
    child: Container(
      width: double.infinity,
      padding: chrome.frontmatterPadding == 12.0
          ? const EdgeInsets.all(12.0)
          : EdgeInsets.all(chrome.frontmatterPadding),
      decoration: BoxDecoration(
        color: theme.codeBackground.withValues(
          alpha: chrome.frontmatterBackgroundAlpha,
        ),
        borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
        border: Border.all(color: theme.border, width: chrome.cardBorderWidth),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                padding:
                    chrome.frontmatterBadgePaddingHorizontal == 6.0 &&
                        chrome.frontmatterBadgePaddingVertical == 2.0
                    ? const EdgeInsets.symmetric(horizontal: 6.0, vertical: 2.0)
                    : EdgeInsets.symmetric(
                        horizontal: chrome.frontmatterBadgePaddingHorizontal,
                        vertical: chrome.frontmatterBadgePaddingVertical,
                      ),
                decoration: BoxDecoration(
                  color: theme.accent.withValues(
                    alpha: chrome.frontmatterBadgeFillAlpha,
                  ),
                  borderRadius: BorderRadius.circular(
                    chrome.frontmatterBadgeBorderRadius,
                  ),
                ),
                child: MarkdownRichText(
                  formatLabel,
                  style: TextStyle(
                    color: theme.accent,
                    fontSize: theme.fontSize * chrome.frontmatterBadgeFontScale,
                    fontWeight: FontWeight.w700,
                    letterSpacing: chrome.frontmatterBadgeLetterSpacing,
                    fontFamily: theme.fontFamily,
                  ),
                ),
              ),
              chrome.frontmatterHeaderGap == 8.0
                  ? const SizedBox(width: 8.0)
                  : SizedBox(width: chrome.frontmatterHeaderGap),
              MarkdownRichText(
                'Frontmatter',
                style: TextStyle(
                  color: theme.muted,
                  fontSize: theme.fontSize * chrome.frontmatterTitleFontScale,
                  fontWeight: FontWeight.w600,
                  fontFamily: theme.fontFamily,
                ),
              ),
            ],
          ),
          chrome.frontmatterBodyTopSpacing == 8.0
              ? const SizedBox(height: 8.0)
              : SizedBox(height: chrome.frontmatterBodyTopSpacing),
          if (entries.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final MapEntry<String, Object?> entry in entries.entries)
                  Padding(
                    padding: chrome.frontmatterEntryVerticalPadding == 2.5
                        ? const EdgeInsets.symmetric(vertical: 2.5)
                        : EdgeInsets.symmetric(
                            vertical: chrome.frontmatterEntryVerticalPadding,
                          ),
                    child: _buildFrontmatterRow(entry.key, entry.value, theme),
                  ),
              ],
            )
          else if (node.raw.trim().isNotEmpty)
            MarkdownRichText(
              node.raw.trim(),
              style: theme.codeTextStyle(
                fontSizeOverride:
                    theme.fontSize * chrome.frontmatterRawFontScale,
              ),
            ),
        ],
      ),
    ),
  );
}

Widget _buildFrontmatterRow(
  String key,
  Object? value,
  MarkdownThemeData theme,
) {
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  final TextStyle keyStyle = TextStyle(
    color: theme.muted,
    fontSize: theme.fontSize * chrome.frontmatterValueFontScale,
    fontWeight: FontWeight.w600,
    fontFamily: theme.fontFamily,
  );
  final TextStyle valStyle = TextStyle(
    color: theme.foreground,
    fontSize: theme.fontSize * chrome.frontmatterValueFontScale,
    fontFamily: theme.fontFamily,
  );
  final EdgeInsetsDirectional nestedIndent = chrome.frontmatterPadding == 12.0
      ? const EdgeInsetsDirectional.only(start: 12.0)
      : EdgeInsetsDirectional.only(start: chrome.frontmatterPadding);
  final EdgeInsets entryPadding = chrome.frontmatterEntryVerticalPadding == 2.5
      ? const EdgeInsets.symmetric(vertical: 2.5)
      : EdgeInsets.symmetric(vertical: chrome.frontmatterEntryVerticalPadding);

  if (value is Map<String, Object?>) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        MarkdownRichText('$key:', style: keyStyle),
        if (value.isNotEmpty)
          Padding(
            padding: nestedIndent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final MapEntry<String, Object?> child in value.entries)
                  Padding(
                    padding: entryPadding,
                    child: _buildFrontmatterRow(child.key, child.value, theme),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  if (value is List<Object?>) {
    final bool hasStructuredItem = value.any(
      (Object? item) => item is Map<String, Object?> || item is List<Object?>,
    );
    if (hasStructuredItem) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          MarkdownRichText('$key:', style: keyStyle),
          Padding(
            padding: nestedIndent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final Object? item in value)
                  Padding(
                    padding: entryPadding,
                    child: _buildFrontmatterListItem(
                      item,
                      theme,
                      valStyle,
                      nestedIndent,
                      entryPadding,
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    }
    final EdgeInsets chipPadding =
        chrome.frontmatterChipPaddingHorizontal == 7.0 &&
            chrome.frontmatterChipPaddingVertical == 2.0
        ? const EdgeInsets.symmetric(horizontal: 7.0, vertical: 2.0)
        : EdgeInsets.symmetric(
            horizontal: chrome.frontmatterChipPaddingHorizontal,
            vertical: chrome.frontmatterChipPaddingVertical,
          );
    return Wrap(
      spacing: chrome.frontmatterChipSpacing,
      runSpacing: chrome.frontmatterChipRunSpacing,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        MarkdownRichText('$key:', style: keyStyle),
        for (final Object? item in value)
          Container(
            padding: chipPadding,
            decoration: BoxDecoration(
              color: theme.border.withValues(
                alpha: chrome.frontmatterChipFillAlpha,
              ),
              borderRadius: BorderRadius.circular(
                chrome.frontmatterChipBorderRadius,
              ),
            ),
            child: MarkdownRichText(
              item is String ? item.trimRight() : '${item ?? ''}',
              style: valStyle,
            ),
          ),
      ],
    );
  }

  final String displayValue = value is String
      ? value.trimRight()
      : '${value ?? ''}';
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      MarkdownRichText('$key: ', style: keyStyle),
      Expanded(child: MarkdownRichText(displayValue, style: valStyle)),
    ],
  );
}

Widget _buildFrontmatterListItem(
  Object? item,
  MarkdownThemeData theme,
  TextStyle valStyle,
  EdgeInsetsDirectional nestedIndent,
  EdgeInsets entryPadding,
) {
  if (item is Map<String, Object?>) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final MapEntry<String, Object?> child in item.entries)
          Padding(
            padding: entryPadding,
            child: _buildFrontmatterRow(child.key, child.value, theme),
          ),
      ],
    );
  }
  if (item is List<Object?>) {
    return Padding(
      padding: nestedIndent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final Object? nested in item)
            Padding(
              padding: entryPadding,
              child: _buildFrontmatterListItem(
                nested,
                theme,
                valStyle,
                nestedIndent,
                entryPadding,
              ),
            ),
        ],
      ),
    );
  }
  final String text = item is String ? item.trimRight() : '${item ?? ''}';
  return MarkdownRichText(text, style: valStyle);
}

Widget _buildHeading(
  BuildContext context,
  HeadingNode node,
  MarkdownBlockRenderContext renderContext, {
  bool isTopLevel = false,
  bool? emitTopLevelSemantics,
}) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final bool emitHeaderSemantics = switch (renderContext
      .renderOptions
      .headingSemantics) {
    MarkdownHeadingSemantics.all => true,
    MarkdownHeadingSemantics.topLevel => emitTopLevelSemantics ?? isTopLevel,
    MarkdownHeadingSemantics.none => false,
  };
  final double topPad = node.level <= 2
      ? bm.majorHeadingTopPadding
      : bm.minorHeadingTopPadding;
  final Widget headingCore;
  if (canBuildFastSimpleInlines(node.children)) {
    final MarkdownRenderEnvironment env =
        renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
    final TextStyle effectiveStyle = env.resolveTextStyle(
      theme.headingTextStyle(node.level),
    );
    final ({InlineSpan span, String plainText}) built =
        buildFastSimpleInlineSpan(
          node.children,
          effectiveStyle,
          theme,
          softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
        );
    headingCore = FastMarkdownText(
      span: built.span,
      plainText: built.plainText,
      effectiveStyle: effectiveStyle,
      resolvedTextAlign: renderContext.textAlign,
      resolvedTextDirection: env.textDirection,
      resolvedTextScaler: env.textScaler,
      resolvedLocale: env.locale,
      selectionRegistrar: env.selectionRegistrar,
      selectionColor: env.selectionColor,
      selectionMouseCursor: env.selectionMouseCursor,
      useLeafRenderBox: true,
      topPadding: topPad,
      dividerSpacing: node.level <= 2 ? bm.headingDividerSpacing : 0.0,
      dividerThickness: bm.headingDividerThickness,
      dividerColor: node.level <= 2 ? theme.border : null,
      selectionToken: _selectionTokenOf(node, renderContext),
    );
  } else {
    headingCore = Padding(
      padding: EdgeInsets.only(top: topPad),
      child: Column(
        crossAxisAlignment: _crossAxisForTextAlign(renderContext.textAlign),
        textDirection:
            renderContext.textAlign == TextAlign.left ||
                renderContext.textAlign == TextAlign.right
            ? TextDirection.ltr
            : null,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          MarkdownInlineText(
            nodes: node.children,
            baseStyle: theme.headingTextStyle(node.level),
            theme: theme,
            delegates: renderContext.delegates,
            urlPolicy: renderContext.urlPolicy,
            controller: renderContext.controller,
            textAlign: renderContext.textAlign,
            remoteImagesApproved: renderContext.remoteImagesApproved,
            onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
            environment: renderContext.environment,
            positionSpan: renderContext.inlinePositionSpan,
            resolveHtml: renderContext.resolveHtml,
            softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
            selectionToken: _selectionTokenOf(node, renderContext),
          ),
          if (node.level <= 2) ...<Widget>[
            bm.headingDividerSpacing == 6.0
                ? const SizedBox(height: 6.0)
                : SizedBox(height: bm.headingDividerSpacing),
            ColoredBox(
              color: theme.border,
              child: bm.headingDividerThickness == 1.0
                  ? const SizedBox(width: double.infinity, height: 1.0)
                  : SizedBox(
                      width: double.infinity,
                      height: bm.headingDividerThickness,
                    ),
            ),
          ],
        ],
      ),
    );
  }

  final Widget headingContent = emitHeaderSemantics
      ? Semantics(
          header: true,
          headingLevel: node.level.clamp(1, 6),
          child: headingCore,
        )
      : headingCore;

  if (isTopLevel || renderContext.controller == null) {
    return headingContent;
  }

  return MarkdownAnchorTarget(
    slugs: headingAnchorSlugs(node, renderContext.headingSlugStyle),
    controller: renderContext.controller,
    child: headingContent,
  );
}

/// The selection token of the text leaves that [node] builds itself: its
/// `contentIdentity` in a reading view, none in a stream (see
/// `RenderMarkdownParagraph.selectionToken`).
Object? _selectionTokenOf(
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext,
) => renderContext.streamActiveListenable == null ? node.contentIdentity : null;

Widget _buildParagraph(
  BuildContext context,
  ParagraphNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownThemeData theme = renderContext.theme;
  if (node.children.length == 1) {
    final MarkdownInlineNode single = node.children.first;
    if (single is ImageNode) {
      return Align(
        alignment:
            _floatAlignment(single.align) ??
            _alignmentForTextAlign(renderContext.textAlign),
        child: buildMarkdownImageWidget(
          context: context,
          node: single,
          theme: theme,
          delegates: renderContext.delegates,
          urlPolicy: renderContext.urlPolicy,
          remoteImagesApproved: renderContext.remoteImagesApproved,
          onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
        ),
      );
    }
    if (single is PictureInlineNode) {
      final ImageNode syntheticImage;
      if (renderContext.resolveHtml) {
        final String chosen = selectPictureSource(single, theme.brightness);
        syntheticImage = ImageNode(
          destination: chosen,
          alt: single.alt,
          title: single.title,
          width: single.width,
          height: single.height,
          widthText: single.widthText,
          heightText: single.heightText,
          align: single.align,
          span: single.span,
        );
      } else {
        final String chosen = theme.brightness == Brightness.dark
            ? (single.darkSource.isNotEmpty
                  ? single.darkSource
                  : single.lightSource)
            : (single.lightSource.isNotEmpty
                  ? single.lightSource
                  : single.darkSource);
        syntheticImage = ImageNode(
          destination: chosen,
          alt: single.alt,
          span: single.span,
        );
      }
      return Align(
        alignment:
            _floatAlignment(syntheticImage.align) ??
            _alignmentForTextAlign(renderContext.textAlign),
        child: buildMarkdownImageWidget(
          context: context,
          node: syntheticImage,
          theme: theme,
          delegates: renderContext.delegates,
          urlPolicy: renderContext.urlPolicy,
          remoteImagesApproved: renderContext.remoteImagesApproved,
          onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
        ),
      );
    }
  }

  return buildFastOrRichInlineText(
    context,
    nodes: node.children,
    baseStyle: theme.bodyTextStyle(),
    theme: theme,
    delegates: renderContext.delegates,
    urlPolicy: renderContext.urlPolicy,
    controller: renderContext.controller,
    textAlign: renderContext.textAlign,
    remoteImagesApproved: renderContext.remoteImagesApproved,
    onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
    environment: renderContext.environment,
    effectiveStyleOverride: renderContext.resolvedBodyStyle,
    positionSpan: renderContext.inlinePositionSpan,
    resolveHtml: renderContext.resolveHtml,
    softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
    selectionToken: _selectionTokenOf(node, renderContext),
  );
}

Widget _buildCodeBlock(
  BuildContext context,
  CodeBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownDiagramBuilder? diagramBuilder =
      renderContext.delegates.diagramBuilder;
  final MarkdownCodeBlockBuilder? codeBuilder =
      renderContext.delegates.codeBlockBuilder;
  if (diagramBuilder != null || codeBuilder != null) {
    return _ConsumerCodeBlockHost(node: node, renderContext: renderContext);
  }
  return _buildDefaultCodeBlock(node, renderContext);
}

Widget _buildDefaultCodeBlock(
  CodeBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  if (renderContext.delegates.enableBuiltInMermaid &&
      node.language?.toLowerCase() == 'mermaid') {
    final ValueListenable<bool>? streamActiveListenable =
        renderContext.streamActiveListenable;
    final bool isStreamingIncomplete =
        node.isFenced &&
        !node.isFenceClosed &&
        (streamActiveListenable?.value ?? false);
    return BuiltInMermaidDiagram(
      key: ValueKey<String>('mermaid-${node.blockId}'),
      node: node,
      theme: renderContext.theme,
      isStreamingIncomplete: isStreamingIncomplete,
      streamActiveListenable: streamActiveListenable,
      onTapMermaid: renderContext.delegates.onTapMermaid,
    );
  }

  return _MarkdownCodeBlock(
    key: ValueKey<String>('code-${node.blockId}'),
    node: node,
    theme: renderContext.theme,
    environment: renderContext.environment,
    selectionToken: _selectionTokenOf(node, renderContext),
    showHorizontalScrollbar: renderContext.renderOptions.horizontalScrollbar,
  );
}

final class _ConsumerCodeBlockHost extends StatelessWidget {
  const _ConsumerCodeBlockHost({
    required this.node,
    required this.renderContext,
  });

  final CodeBlockNode node;
  final MarkdownBlockRenderContext renderContext;

  @override
  Widget build(BuildContext context) {
    final MarkdownDiagramBuilder? diagramBuilder =
        renderContext.delegates.diagramBuilder;
    if (diagramBuilder != null) {
      final Widget? diagram = diagramBuilder(context, node);
      if (diagram != null) {
        return diagram;
      }
    }

    if (renderContext.delegates.enableBuiltInMermaid &&
        node.language?.toLowerCase() == 'mermaid') {
      return _buildDefaultCodeBlock(node, renderContext);
    }

    final MarkdownCodeBlockBuilder? codeBuilder =
        renderContext.delegates.codeBlockBuilder;
    if (codeBuilder != null) {
      return codeBuilder(context, node);
    }

    return _buildDefaultCodeBlock(node, renderContext);
  }
}

final class _MarkdownCodeBlock extends StatefulWidget {
  const _MarkdownCodeBlock({
    super.key,
    required this.node,
    required this.theme,
    this.environment,
    this.selectionToken,
    this.showHorizontalScrollbar = true,
  });

  final CodeBlockNode node;
  final MarkdownThemeData theme;
  final MarkdownRenderEnvironment? environment;
  final Object? selectionToken;
  final bool showHorizontalScrollbar;

  @override
  State<_MarkdownCodeBlock> createState() => _MarkdownCodeBlockState();
}

final class _MarkdownCodeBlockState extends State<_MarkdownCodeBlock> {
  bool _copied = false;
  Timer? _resetTimer;

  Widget? _cachedHeader;
  MarkdownThemeData? _headerTheme;
  String? _headerBadgeText;
  bool? _headerCopied;
  TextDirection? _headerDir;
  TextScaler? _headerScaler;
  Locale? _headerLocale;
  TextStyle? _headerDefaultStyle;
  bool? _headerBoldText;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  void _copyCode() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.node.literal)));
    _resetTimer?.cancel();
    setState(() {
      _copied = true;
    });
    _resetTimer = Timer(
      widget.theme.chromeMetrics.codeCopyFeedbackDuration,
      () {
        if (mounted) {
          setState(() {
            _copied = false;
          });
        }
      },
    );
  }

  Widget _buildHeader(
    MarkdownThemeData theme,
    MarkdownRenderEnvironment env,
    String badgeText,
  ) {
    final Widget? cached = _cachedHeader;
    if (cached != null &&
        _headerTheme == theme &&
        _headerBadgeText == badgeText &&
        _headerCopied == _copied &&
        _headerDir == env.textDirection &&
        _headerScaler == env.textScaler &&
        _headerLocale == env.locale &&
        _headerDefaultStyle == env.defaultTextStyle &&
        _headerBoldText == env.boldText) {
      return cached;
    }

    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final TextStyle badgeStyle = env.resolveTextStyle(
      TextStyle(
        color: theme.muted,
        fontSize: theme.codeFontSize * chrome.codeBadgeFontScale,
        fontWeight: FontWeight.w600,
        fontFamily: theme.effectiveCodeFontFamily,
        fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
      ),
    );
    final String copyLabel = _copied ? 'Copied' : 'Copy';
    final TextStyle copyStyle = env.resolveTextStyle(
      TextStyle(
        color: _copied ? theme.accent : theme.muted,
        fontSize: theme.fontSize * chrome.codeCopyFontScale,
        fontWeight: FontWeight.w600,
        fontFamily: theme.fontFamily,
      ),
    );
    final EdgeInsets badgePadding =
        chrome.codeBadgePaddingHorizontal == 6.0 &&
            chrome.codeBadgePaddingVertical == 2.0
        ? const EdgeInsets.symmetric(horizontal: 6.0, vertical: 2.0)
        : EdgeInsets.symmetric(
            horizontal: chrome.codeBadgePaddingHorizontal,
            vertical: chrome.codeBadgePaddingVertical,
          );

    final Widget header = Container(
      padding:
          chrome.codeHeaderPaddingHorizontal == 12.0 &&
              chrome.codeHeaderPaddingVertical == 6.0
          ? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0)
          : EdgeInsets.symmetric(
              horizontal: chrome.codeHeaderPaddingHorizontal,
              vertical: chrome.codeHeaderPaddingVertical,
            ),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: theme.border,
            width: chrome.cardBorderWidth,
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          SelectionContainer.disabled(
            child: ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.border.withValues(
                    alpha: chrome.codeBadgeFillAlpha,
                  ),
                  borderRadius: BorderRadius.circular(
                    chrome.codeBadgeBorderRadius,
                  ),
                ),
                child: Padding(
                  padding: badgePadding,
                  child: FastMarkdownText(
                    span: TextSpan(text: badgeText, style: badgeStyle),
                    plainText: badgeText,
                    effectiveStyle: badgeStyle,
                    resolvedTextAlign: TextAlign.start,
                    resolvedTextDirection: env.textDirection,
                    resolvedTextScaler: env.textScaler,
                    resolvedLocale: env.locale,
                    selectionRegistrar: null,
                    findable: false,
                  ),
                ),
              ),
            ),
          ),
          SelectionContainer.disabled(
            child: MarkdownInteractiveAction(
              onActivate: _copyCode,
              semanticLabel: _copied ? 'Copied' : 'Copy code',
              focusBorderColor: theme.accent,
              focusBorderRadius: chrome.focusBorderRadius,
              focusBorderWidth: chrome.focusBorderWidth,
              child: Padding(
                padding: badgePadding,
                child: FastMarkdownText(
                  span: TextSpan(text: copyLabel, style: copyStyle),
                  plainText: copyLabel,
                  effectiveStyle: copyStyle,
                  resolvedTextAlign: TextAlign.start,
                  resolvedTextDirection: env.textDirection,
                  resolvedTextScaler: env.textScaler,
                  resolvedLocale: env.locale,
                  selectionRegistrar: null,
                  findable: false,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    _cachedHeader = header;
    _headerTheme = theme;
    _headerBadgeText = badgeText;
    _headerCopied = _copied;
    _headerDir = env.textDirection;
    _headerScaler = env.textScaler;
    _headerLocale = env.locale;
    _headerDefaultStyle = env.defaultTextStyle;
    _headerBoldText = env.boldText;
    return header;
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final MarkdownRenderEnvironment env =
        widget.environment ?? MarkdownRenderEnvironment.resolve(context);
    final String? lang = widget.node.language;
    final String badgeText = (lang != null && lang.isNotEmpty) ? lang : 'code';
    final String trimmed = widget.node.literal.endsWith('\n')
        ? widget.node.literal.substring(0, widget.node.literal.length - 1)
        : widget.node.literal;
    final TextStyle codeStyle = env.resolveTextStyle(theme.codeTextStyle());

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.codeBackground,
        borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
        border: Border.all(color: theme.border, width: chrome.cardBorderWidth),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildHeader(theme, env, badgeText),
          MarkdownHorizontalOverflowBox(
            padding: chrome.codeBodyPadding == 12.0
                ? const EdgeInsets.all(12.0)
                : EdgeInsets.all(chrome.codeBodyPadding),
            textDirection: env.textDirection,
            theme: theme,
            showScrollbar: widget.showHorizontalScrollbar,
            focusBorderRadius: chrome.cardBorderRadius,
            child: FastMarkdownText(
              span: TextSpan(text: trimmed, style: codeStyle),
              plainText: trimmed,
              effectiveStyle: codeStyle,
              resolvedTextAlign: TextAlign.start,
              resolvedTextDirection: env.textDirection,
              resolvedTextScaler: env.textScaler,
              resolvedLocale: env.locale,
              selectionRegistrar: env.selectionRegistrar,
              selectionColor: env.selectionColor,
              selectionMouseCursor: env.selectionMouseCursor,
              selectionToken: widget.selectionToken,
            ),
          ),
        ],
      ),
    );
  }
}

Widget _buildBlockQuote(
  BuildContext context,
  BlockQuoteNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownBlockRenderContext effectiveContext = _ensureNestedInsetContext(
    context,
    node,
    renderContext,
  );
  final MarkdownThemeData theme = effectiveContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownThemeData quoteTheme = theme.copyWith(
    foreground: theme.effectiveBlockquoteForeground,
    codeForeground: theme.codeForeground ?? theme.foreground,
  );
  if (effectiveContext.nestedBlockWrap & 2 == 0 &&
      node.children.length == 1 &&
      node.children.first is ParagraphNode) {
    final ParagraphNode para = node.children.first as ParagraphNode;
    if (canBuildFastSimpleInlines(para.children)) {
      final MarkdownRenderEnvironment env =
          effectiveContext.environment ??
          MarkdownRenderEnvironment.resolve(context);
      final TextStyle effectiveStyle = env.resolveTextStyle(
        quoteTheme.bodyTextStyle(),
      );
      final ({InlineSpan span, String plainText}) built =
          buildFastSimpleInlineSpan(
            para.children,
            effectiveStyle,
            quoteTheme,
            softBreakAsHardBreak: effectiveContext.softBreakAsHardBreak,
          );
      final EdgeInsetsGeometry fastPadding =
          bm.blockquoteBorderWidth == 4.0 &&
              bm.blockquotePaddingStart == 14.0 &&
              bm.blockquotePaddingEnd == 12.0 &&
              bm.blockquotePaddingVertical == 10.0
          ? (env.textDirection == TextDirection.rtl
                ? _defaultBlockQuoteFastPaddingRtl
                : _defaultBlockQuoteFastPaddingLtr)
          : EdgeInsetsDirectional.fromSTEB(
              bm.blockquoteBorderWidth + bm.blockquotePaddingStart,
              bm.blockquotePaddingVertical,
              bm.blockquotePaddingEnd,
              bm.blockquotePaddingVertical,
            );
      final Widget fastQuote = FastMarkdownText(
        span: built.span,
        plainText: built.plainText,
        effectiveStyle: effectiveStyle,
        resolvedTextAlign: effectiveContext.textAlign,
        resolvedTextDirection: env.textDirection,
        resolvedTextScaler: env.textScaler,
        resolvedLocale: env.locale,
        selectionRegistrar: env.selectionRegistrar,
        selectionColor: env.selectionColor,
        selectionMouseCursor: env.selectionMouseCursor,
        contentPadding: fastPadding,
        backgroundColor: theme.effectiveBlockquoteBackground,
        startBorderColor: theme.effectiveBlockquoteBorder,
        startBorderWidth: bm.blockquoteBorderWidth,
        expandWidth: true,
        selectionToken: _selectionTokenOf(node, effectiveContext),
      );
      if (effectiveContext.nestedInsetMemo == null) {
        return fastQuote;
      }
      return _maybeWrapNestedContainerOverflow(
        context,
        node,
        effectiveContext,
        ownInset: containerOwnHorizontalInset(
          node,
          theme,
          theme.fontSize,
          TextScaler.noScaling,
        ),
        env: env,
        child: fastQuote,
      );
    }
  }
  final MarkdownBlockRenderContext quoteContext = effectiveContext.copyWith(
    theme: quoteTheme,
  );
  final Widget container = Container(
    width: double.infinity,
    padding:
        bm.blockquotePaddingStart == 14.0 &&
            bm.blockquotePaddingEnd == 12.0 &&
            bm.blockquotePaddingVertical == 10.0
        ? _defaultBlockQuoteContainerPadding
        : EdgeInsetsDirectional.fromSTEB(
            bm.blockquotePaddingStart,
            bm.blockquotePaddingVertical,
            bm.blockquotePaddingEnd,
            bm.blockquotePaddingVertical,
          ),
    decoration: BoxDecoration(
      color: theme.effectiveBlockquoteBackground,
      border: BorderDirectional(
        start: BorderSide(
          color: theme.effectiveBlockquoteBorder,
          width: bm.blockquoteBorderWidth,
        ),
      ),
    ),
    child: _buildBlockColumn(context, node.children, quoteContext),
  );
  if (effectiveContext.nestedInsetMemo == null) {
    return container;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: containerOwnHorizontalInset(
      node,
      theme,
      theme.fontSize,
      TextScaler.noScaling,
    ),
    child: container,
  );
}

Widget _buildAlert(
  BuildContext context,
  AlertNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownBlockRenderContext effectiveContext = _ensureNestedInsetContext(
    context,
    node,
    renderContext,
  );
  final MarkdownThemeData theme = effectiveContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownAlertBuilder? builder = effectiveContext.delegates.alertBuilder;
  if (builder != null) {
    final Widget customAlert = builder(
      context,
      node,
      _buildBlockColumn(context, node.children, effectiveContext),
    );
    if (effectiveContext.nestedInsetMemo == null) {
      return customAlert;
    }
    return _maybeWrapNestedContainerOverflow(
      context,
      node,
      effectiveContext,
      ownInset: containerOwnHorizontalInset(
        node,
        theme,
        theme.fontSize,
        TextScaler.noScaling,
      ),
      child: customAlert,
    );
  }
  final MarkdownAlertColors colors = theme.alertPalette.forKind(node.kind);
  final String glyph = _alertGlyph(node.kind);
  final Widget iconBadge = Container(
    width: bm.alertIconBadgeSize,
    height: bm.alertIconBadgeSize,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: colors.border.withValues(alpha: bm.alertIconBadgeFillAlpha),
      shape: BoxShape.circle,
    ),
    child: Text(
      glyph,
      style: TextStyle(
        color: colors.foreground,
        fontSize: bm.alertIconFontSize,
        fontWeight: FontWeight.w800,
        height: 1.0,
      ),
    ),
  );

  final Widget alertWidget = Semantics(
    container: true,
    label: '${node.title} alert',
    child: Container(
      width: double.infinity,
      padding:
          bm.alertPaddingStart == 14.0 &&
              bm.alertPaddingEnd == 14.0 &&
              bm.alertPaddingTop == 10.0 &&
              bm.alertPaddingBottom == 12.0
          ? _defaultAlertPadding
          : EdgeInsetsDirectional.fromSTEB(
              bm.alertPaddingStart,
              bm.alertPaddingTop,
              bm.alertPaddingEnd,
              bm.alertPaddingBottom,
            ),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: bm.alertBorderRadius == 8.0
            ? _defaultAlertBorderRadius
            : BorderRadiusDirectional.only(
                topEnd: Radius.circular(bm.alertBorderRadius),
                bottomEnd: Radius.circular(bm.alertBorderRadius),
              ),
        border: BorderDirectional(
          start: BorderSide(color: colors.border, width: bm.alertBorderWidth),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SelectionContainer.disabled(
            child: ExcludeSemantics(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  MarkdownSuppressBaseline(child: iconBadge),
                  bm.alertHeaderGap == 8.0
                      ? const SizedBox(width: 8.0)
                      : SizedBox(width: bm.alertHeaderGap),
                  Text(
                    node.title,
                    style: TextStyle(
                      color: colors.foreground,
                      fontSize: theme.fontSize * bm.alertTitleFontScale,
                      fontWeight: FontWeight.w700,
                      fontFamily: theme.fontFamily,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (node.children.isNotEmpty) ...<Widget>[
            bm.alertBodySpacing == 8.0
                ? const SizedBox(height: 8.0)
                : SizedBox(height: bm.alertBodySpacing),
            _buildBlockColumn(context, node.children, effectiveContext),
          ],
        ],
      ),
    ),
  );
  if (effectiveContext.nestedInsetMemo == null) {
    return alertWidget;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: containerOwnHorizontalInset(
      node,
      theme,
      theme.fontSize,
      TextScaler.noScaling,
    ),
    child: alertWidget,
  );
}

String _alertGlyph(AlertKind kind) {
  switch (kind) {
    case AlertKind.note:
      return 'i';
    case AlertKind.tip:
      return '✦';
    case AlertKind.important:
      return '!';
    case AlertKind.warning:
      return '▲';
    case AlertKind.caution:
      return '×';
  }
}

TextStyle _listMarkerStyle(
  MarkdownRenderEnvironment env,
  MarkdownThemeData theme,
) => env.resolveTextStyle(theme.bodyTextStyle(color: theme.muted));

double _listOrderedMarkerWidth(
  ListNode node,
  MarkdownListMetrics lm,
  MarkdownRenderEnvironment env,
  MarkdownThemeData theme,
) => node.ordered
    ? lm.orderedMarkerWidth(
        start: node.start,
        itemCount: node.items.length,
        delimiterLength: node.delimiter.length,
        fontSize: theme.fontSize,
        textScaler: env.textScaler,
      )
    : 0.0;

SizedBox _listMarkerGapBox(MarkdownListMetrics lm, MarkdownThemeData theme) {
  final double effMarkerGap = lm.effectiveMarkerGap(theme.fontSize);
  return effMarkerGap == 8.0
      ? const SizedBox(width: 8.0)
      : SizedBox(width: effMarkerGap);
}

String _listBulletFor(int listDepth) => switch (listDepth % 3) {
  0 => '•',
  1 => '◦',
  _ => '▪',
};

double _listItemGap(ListNode node, MarkdownListMetrics lm) =>
    node.tight ? lm.tightItemSpacing : lm.looseItemSpacing;

Widget _buildList(
  BuildContext context,
  ListNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final List<ListItemNode> items = node.items;
  if (items.isEmpty) {
    return const SizedBox.shrink();
  }
  final MarkdownRenderEnvironment env =
      renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
  final MarkdownBlockRenderContext effectiveContext = _ensureNestedInsetContext(
    context,
    node,
    renderContext,
    env: env,
  );
  final MarkdownThemeData theme = effectiveContext.theme;
  final MarkdownListMetrics lm = theme.listMetrics;
  final MarkdownBlockRenderContext childContext = effectiveContext.copyWith(
    listDepth: effectiveContext.listDepth + 1,
  );
  final TextStyle markerStyle = _listMarkerStyle(env, theme);
  final double orderedWidth = _listOrderedMarkerWidth(node, lm, env, theme);
  final SizedBox markerGapBox = _listMarkerGapBox(lm, theme);
  final String? sharedBullet;
  final TextSpan? sharedBulletSpan;
  final ListMarkerKey? sharedBulletKey;
  if (!node.ordered) {
    sharedBullet = _listBulletFor(effectiveContext.listDepth);
    sharedBulletSpan = TextSpan(text: sharedBullet, style: markerStyle);
    sharedBulletKey = effectiveContext.listMarkerPainters == null
        ? null
        : ListMarkerKey(
            glyph: sharedBullet,
            style: markerStyle,
            width: lm.effectiveUnorderedMarkerWidth(theme.fontSize),
            textDirection: env.textDirection,
            textScaler: env.textScaler,
            locale: env.locale,
          );
  } else {
    sharedBullet = null;
    sharedBulletSpan = null;
    sharedBulletKey = null;
  }

  // What every item of this list is built from besides its own node and the
  // render context; an ordered item adds its index.
  final Object listFacts = (
    node.ordered,
    node.start,
    node.delimiter,
    node.tight,
    orderedWidth,
    markerStyle,
    markerGapBox.width,
    sharedBullet,
    env,
  );
  // A list of two or more items keys each item by its blockId, so an
  // inserted or removed item moves the elements after it.
  final bool keyed = items.length > 1;
  Widget item(int i) => _buildNestedBlock(
    effectiveContext,
    items[i],
    (listFacts, node.ordered ? i : -1),
    () => _wrapNestedBlockScope(
      effectiveContext,
      items[i],
      key: keyed ? ValueKey<String>(items[i].blockId) : null,
      _buildListItem(
        context,
        items[i],
        effectiveContext,
        ordered: node.ordered,
        index: i,
        start: node.start,
        delimiter: node.delimiter,
        tight: node.tight,
        childContextOverride: childContext,
        envOverride: env,
        markerStyleOverride: markerStyle,
        orderedMarkerWidth: orderedWidth,
        markerGapBoxOverride: markerGapBox,
        sharedBullet: sharedBullet,
        sharedBulletSpan: sharedBulletSpan,
        sharedBulletKey: sharedBulletKey,
        key: keyed ? ValueKey<String>(items[i].blockId) : null,
      ),
    ),
  );

  final Widget listWidget;
  if (items.length == 1) {
    listWidget = item(0);
  } else {
    final double itemGap = _listItemGap(node, lm);
    listWidget = FirstChildBaselineColumn(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: itemGap,
      children: <Widget>[for (int i = 0; i < items.length; i++) item(i)],
    );
  }
  if (effectiveContext.nestedInsetMemo == null) {
    return listWidget;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: containerOwnHorizontalInset(
      node,
      theme,
      theme.fontSize,
      env.textScaler,
    ),
    env: env,
    child: listWidget,
  );
}

Widget _buildListItem(
  BuildContext context,
  ListItemNode item,
  MarkdownBlockRenderContext renderContext, {
  required bool ordered,
  required int index,
  required int start,
  required String delimiter,
  required bool tight,
  MarkdownBlockRenderContext? childContextOverride,
  MarkdownRenderEnvironment? envOverride,
  TextStyle? markerStyleOverride,
  double? orderedMarkerWidth,
  SizedBox? markerGapBoxOverride,
  String? sharedBullet,
  TextSpan? sharedBulletSpan,
  ListMarkerKey? sharedBulletKey,
  Key? key,
}) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownListMetrics lm = theme.listMetrics;
  final MarkdownBlockRenderContext childContext =
      childContextOverride ??
      renderContext.copyWith(listDepth: renderContext.listDepth + 1);

  final Widget marker;
  if (item.isTaskItem) {
    final bool checked = item.taskState ?? false;
    final MarkdownRenderEnvironment env =
        envOverride ??
        renderContext.environment ??
        MarkdownRenderEnvironment.resolve(context);
    final TextStyle bodyStyle =
        renderContext.resolvedBodyStyle ??
        env.resolveTextStyle(theme.bodyTextStyle());
    final ListMarkerPainters? painters = renderContext.listMarkerPainters;
    final double bodyBaseline = painters != null
        ? painters.bodyBaselineFor(
            style: bodyStyle,
            textDirection: env.textDirection,
            textScaler: env.textScaler,
            locale: env.locale,
          )
        : measureBodyAlphabeticBaseline(
            style: bodyStyle,
            textDirection: env.textDirection,
            textScaler: env.textScaler,
            locale: env.locale,
          );
    final double scale = lm.scaleFactorFor(theme.fontSize);
    final double boxSize = lm.checkboxSize * scale;
    final double borderRadius = lm.checkboxBorderRadius * scale;
    final double borderWidth = lm.checkboxBorderWidth * scale;
    final double glyphSize = lm.checkboxGlyphFontSize * scale;
    final double lineHeightPx = scaledBodyLineHeight(
      fontSize: theme.fontSize,
      lineHeight: theme.lineHeight,
      textScaler: env.textScaler,
    );
    final double topPad = taskCheckboxTopOffset(
      lineHeightPx: lineHeightPx,
      checkboxSize: boxSize,
    );
    marker = MarkdownTaskCheckboxBaseline(
      baselineOffset: bodyBaseline,
      child: SelectionContainer.disabled(
        child: Semantics(
          checked: checked,
          readOnly: true,
          label: checked ? 'Completed task' : 'Incomplete task',
          child: ExcludeSemantics(
            child: Padding(
              padding: EdgeInsets.only(top: topPad),
              child: Container(
                width: boxSize,
                height: boxSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: checked ? theme.accent : const Color(0x00000000),
                  borderRadius: BorderRadius.circular(borderRadius),
                  border: Border.all(
                    color: checked ? theme.accent : theme.muted,
                    width: borderWidth,
                  ),
                ),
                child: checked
                    ? Text(
                        '✓',
                        style: TextStyle(
                          color: theme.effectiveTaskCheckColor,
                          fontSize: glyphSize,
                          fontWeight: FontWeight.w800,
                          height: 1.0,
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  } else if (ordered) {
    final MarkdownRenderEnvironment env =
        envOverride ??
        renderContext.environment ??
        MarkdownRenderEnvironment.resolve(context);
    final String label = '${start + index}$delimiter';
    final TextStyle markerStyle =
        markerStyleOverride ??
        env.resolveTextStyle(theme.bodyTextStyle(color: theme.muted));
    final double resolvedWidth =
        orderedMarkerWidth ??
        lm.orderedMarkerWidth(
          start: start,
          itemCount: index + 1,
          delimiterLength: delimiter.length,
          fontSize: theme.fontSize,
          textScaler: env.textScaler,
        );
    marker = SelectionContainer.disabled(
      child: SizedBox(
        width: resolvedWidth,
        child: FastMarkdownText(
          span: TextSpan(text: label, style: markerStyle),
          plainText: label,
          effectiveStyle: markerStyle,
          resolvedTextAlign: TextAlign.end,
          resolvedTextDirection: env.textDirection,
          resolvedTextScaler: env.textScaler,
          resolvedLocale: env.locale,
          selectionRegistrar: null,
          findable: false,
        ),
      ),
    );
  } else {
    final MarkdownRenderEnvironment env =
        envOverride ??
        renderContext.environment ??
        MarkdownRenderEnvironment.resolve(context);
    final String bullet =
        sharedBullet ??
        switch (renderContext.listDepth % 3) {
          0 => '•',
          1 => '◦',
          _ => '▪',
        };
    final TextStyle markerStyle =
        markerStyleOverride ??
        env.resolveTextStyle(theme.bodyTextStyle(color: theme.muted));
    final ListMarkerPainters? painters = renderContext.listMarkerPainters;
    if (painters != null) {
      marker = MarkdownListBullet(
        markerKey:
            sharedBulletKey ??
            ListMarkerKey(
              glyph: bullet,
              style: markerStyle,
              width: lm.effectiveUnorderedMarkerWidth(theme.fontSize),
              textDirection: env.textDirection,
              textScaler: env.textScaler,
              locale: env.locale,
            ),
        painters: painters,
      );
    } else {
      final TextSpan bulletSpan =
          sharedBulletSpan ?? TextSpan(text: bullet, style: markerStyle);
      marker = SelectionContainer.disabled(
        child: ExcludeSemantics(
          child: SizedBox(
            width: lm.effectiveUnorderedMarkerWidth(theme.fontSize),
            child: FastMarkdownText(
              span: bulletSpan,
              plainText: bullet,
              effectiveStyle: markerStyle,
              resolvedTextAlign: TextAlign.center,
              resolvedTextDirection: env.textDirection,
              resolvedTextScaler: env.textScaler,
              resolvedLocale: env.locale,
              selectionRegistrar: null,
              findable: false,
            ),
          ),
        ),
      );
    }
  }

  final SizedBox gapBox;
  if (markerGapBoxOverride != null) {
    gapBox = markerGapBoxOverride;
  } else {
    final double effGap = lm.effectiveMarkerGap(theme.fontSize);
    gapBox = effGap == 8.0
        ? const SizedBox(width: 8.0)
        : SizedBox(width: effGap);
  }

  return MarkdownItemRow(
    key: key,
    children: <Widget>[
      marker,
      gapBox,
      Expanded(
        child: _buildBlockColumn(
          context,
          item.children,
          childContext,
          spacing: tight
              ? lm.tightChildSpacing
              : theme.blockSpacing * lm.looseChildSpacingFactor,
        ),
      ),
    ],
  );
}

Widget _buildTable(
  BuildContext context,
  TableNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownThemeData theme = renderContext.theme;
  final List<TableCellNode> headers = node.headers;
  final List<List<TableCellNode>> rows = node.rows;
  final List<TableAlignment> alignments = node.alignments;
  final bool hasColspan = tableHasColspan(node);
  int columnCount;
  if (hasColspan) {
    columnCount = tableColumnCount(node);
  } else {
    columnCount = headers.length;
    for (final List<TableCellNode> row in rows) {
      if (row.length > columnCount) {
        columnCount = row.length;
      }
    }
  }
  if (columnCount == 0) {
    return const SizedBox.shrink();
  }

  TableCellNode cellAt(List<TableCellNode> row, int col) {
    if (col < row.length) {
      return row[col];
    }
    final TableAlignment fallbackAlign = col < alignments.length
        ? alignments[col]
        : TableAlignment.none;
    return TableCellNode(alignment: fallbackAlign);
  }

  TableAlignment resolveAlignment(TableCellNode cell, int col) {
    if (cell.alignment != TableAlignment.none) {
      return cell.alignment;
    }
    if (cell.colspan > 1) {
      return rawTableCellIsHtmlHeader(cell)
          ? TableAlignment.center
          : TableAlignment.none;
    }
    if (col < alignments.length) {
      return alignments[col];
    }
    return TableAlignment.none;
  }

  final MarkdownTableMetrics tm = theme.tableMetrics;
  final EdgeInsets cellPadding =
      tm.cellPaddingHorizontal == 12.0 && tm.cellPaddingVertical == 8.0
      ? _defaultTableCellPadding
      : EdgeInsets.symmetric(
          horizontal: tm.cellPaddingHorizontal,
          vertical: tm.cellPaddingVertical,
        );
  final double minColW = tm.minColumnWidth;
  final double maxCellW = math.max(minColW, tm.maxCellWidth);
  final double? fastMinW = minColW > cellPadding.horizontal ? minColW : null;
  final BoxConstraints richCellConstraints =
      minColW == 24.0 && maxCellW == 420.0
      ? _defaultTableCellConstraints
      : BoxConstraints(minWidth: minColW, maxWidth: maxCellW);
  final MarkdownRenderEnvironment? env = renderContext.environment;
  final TextStyle baseBody = theme.bodyTextStyle();
  final TextStyle headerStyle = baseBody.copyWith(fontWeight: FontWeight.w700);
  final TextStyle bodyStyle = baseBody.copyWith(fontWeight: FontWeight.w400);
  final TextStyle? resolvedHeaderStyle = env?.resolveTextStyle(headerStyle);
  final TextStyle? resolvedBodyStyle = env?.resolveTextStyle(bodyStyle);

  Widget buildCell(
    TableCellNode cell,
    int col, {
    required bool isHeader,
    int span = 1,
  }) {
    final TableAlignment alignment = resolveAlignment(cell, col);
    final TextAlign textAlign = _textAlignForTableAlignment(alignment);
    final double effMaxW = span == 1 ? maxCellW : maxCellW * span;
    final double? effFastMinW = span == 1
        ? fastMinW
        : (minColW * span > cellPadding.horizontal ? minColW * span : null);
    final BoxConstraints effRichConstraints = hasColspan
        ? BoxConstraints(minWidth: minColW * span)
        : richCellConstraints;
    final Widget cellContent;
    if (canBuildFastSimpleInlines(cell.children)) {
      cellContent = buildFastOrRichInlineText(
        context,
        nodes: cell.children,
        baseStyle: isHeader ? headerStyle : bodyStyle,
        theme: theme,
        delegates: renderContext.delegates,
        urlPolicy: renderContext.urlPolicy,
        controller: renderContext.controller,
        textAlign: textAlign,
        remoteImagesApproved: renderContext.remoteImagesApproved,
        onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
        environment: env,
        effectiveStyleOverride: isHeader
            ? resolvedHeaderStyle
            : resolvedBodyStyle,
        contentPadding: cellPadding,
        minWidth: effFastMinW,
        maxWidth: hasColspan ? null : effMaxW,
        positionSpan: renderContext.inlinePositionSpan,
        resolveHtml: renderContext.resolveHtml,
        softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
        selectionToken: _selectionTokenOf(node, renderContext),
      );
    } else {
      final AlignmentGeometry boxAlign = _boxAlignmentForTableAlignment(
        alignment,
      );
      final Widget textWidget = buildFastOrRichInlineText(
        context,
        nodes: cell.children,
        baseStyle: isHeader ? headerStyle : bodyStyle,
        theme: theme,
        delegates: renderContext.delegates,
        urlPolicy: renderContext.urlPolicy,
        controller: renderContext.controller,
        textAlign: textAlign,
        remoteImagesApproved: renderContext.remoteImagesApproved,
        onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
        environment: env,
        positionSpan: renderContext.inlinePositionSpan,
        resolveHtml: renderContext.resolveHtml,
        softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
        selectionToken: _selectionTokenOf(node, renderContext),
      );
      cellContent = ConstrainedBox(
        constraints: effRichConstraints,
        child: Padding(
          padding: cellPadding,
          child: Align(
            alignment: boxAlign,
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: textWidget,
          ),
        ),
      );
    }
    if (!isHeader) {
      return cellContent;
    }
    return Semantics(container: true, header: true, child: cellContent);
  }

  final TextDirection resolvedDirection =
      env?.textDirection ??
      Directionality.maybeOf(context) ??
      TextDirection.ltr;

  final Widget tableWidget;
  if (!hasColspan) {
    final List<TableRow> tableRows = <TableRow>[
      if (headers.isNotEmpty)
        TableRow(
          decoration: BoxDecoration(
            color: theme.effectiveTableHeaderBackground,
          ),
          children: <Widget>[
            for (int col = 0; col < columnCount; col++)
              buildCell(cellAt(headers, col), col, isHeader: true),
          ],
        ),
      for (int r = 0; r < rows.length; r++)
        TableRow(
          decoration: r.isOdd
              ? BoxDecoration(color: theme.effectiveTableStripeBackground)
              : null,
          children: <Widget>[
            for (int col = 0; col < columnCount; col++)
              buildCell(cellAt(rows[r], col), col, isHeader: false),
          ],
        ),
    ];
    tableWidget = Table(
      defaultColumnWidth: const IntrinsicColumnWidth(),
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: TableBorder.all(
        color: theme.effectiveTableBorder,
        width: tm.borderWidth,
        borderRadius: tm.borderRadius == 6.0
            ? _defaultTableBorderRadius
            : BorderRadius.circular(tm.borderRadius),
      ),
      children: tableRows,
    );
  } else {
    final List<MarkdownSpanTableCell> spanCells = <MarkdownSpanTableCell>[];
    int rowIndex = 0;

    void addSpanRow(List<TableCellNode> rowCells, {required bool isHeader}) {
      int nextCol = 0;
      forEachActiveTableCell(rowCells, (TableCellNode cell, int col, int span) {
        spanCells.add(
          MarkdownSpanTableCell(
            row: rowIndex,
            column: col,
            colspan: span,
            child: buildCell(cell, col, isHeader: isHeader, span: span),
          ),
        );
        nextCol = col + span;
      }, maxColumns: columnCount);
      while (nextCol < columnCount) {
        final TableAlignment fallbackAlign = nextCol < alignments.length
            ? alignments[nextCol]
            : TableAlignment.none;
        spanCells.add(
          MarkdownSpanTableCell(
            row: rowIndex,
            column: nextCol,
            colspan: 1,
            child: buildCell(
              TableCellNode(alignment: fallbackAlign),
              nextCol,
              isHeader: isHeader,
              span: 1,
            ),
          ),
        );
        nextCol++;
      }
      rowIndex++;
    }

    if (headers.isNotEmpty) {
      addSpanRow(headers, isHeader: true);
    }
    for (int r = 0; r < rows.length; r++) {
      addSpanRow(rows[r], isHeader: false);
    }

    tableWidget = MarkdownSpanTable(
      columnCount: columnCount,
      rowCount: rowIndex,
      hasHeaderRow: headers.isNotEmpty,
      textDirection: resolvedDirection,
      minColumnWidth: minColW,
      maxCellWidth: maxCellW,
      borderColor: theme.effectiveTableBorder,
      borderWidth: tm.borderWidth,
      borderRadius: tm.borderRadius,
      headerBackground: theme.effectiveTableHeaderBackground,
      stripeBackground: theme.effectiveTableStripeBackground,
      cells: spanCells,
    );
  }

  final Widget overflowBox = MarkdownHorizontalOverflowBox(
    textDirection: resolvedDirection,
    theme: theme,
    showScrollbar: renderContext.renderOptions.horizontalScrollbar,
    focusBorderRadius: tm.borderRadius,
    child: tableWidget,
  );

  final int omitted = node.omittedRowCount;
  if (omitted <= 0) {
    return overflowBox;
  }

  final String noticeText =
      '… $omitted more ${omitted == 1 ? 'row' : 'rows'} omitted';
  final TextStyle noticeStyle = theme
      .bodyTextStyle(color: theme.muted)
      .copyWith(fontSize: theme.fontSize * tm.captionFontScale);
  final TextStyle effectiveNoticeStyle =
      env?.resolveTextStyle(noticeStyle) ??
      DefaultTextStyle.of(context).style.merge(noticeStyle);
  final TextScaler resolvedTextScaler =
      env?.textScaler ?? MediaQuery.textScalerOf(context);
  final Locale? resolvedLocale =
      env?.locale ?? Localizations.maybeLocaleOf(context);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      overflowBox,
      Padding(
        padding: EdgeInsets.only(top: tm.captionBottomSpacing),
        child: FastMarkdownText(
          span: TextSpan(text: noticeText, style: effectiveNoticeStyle),
          plainText: noticeText,
          effectiveStyle: effectiveNoticeStyle,
          resolvedTextAlign: TextAlign.start,
          resolvedTextDirection: resolvedDirection,
          resolvedTextScaler: resolvedTextScaler,
          resolvedLocale: resolvedLocale,
          selectionRegistrar: null,
          findable: false,
        ),
      ),
    ],
  );
}

final class _MarkdownDetailsBlock extends StatefulWidget {
  const _MarkdownDetailsBlock({
    super.key,
    required this.node,
    required this.renderContext,
  });

  final DetailsBlockNode node;
  final MarkdownBlockRenderContext renderContext;

  @override
  State<_MarkdownDetailsBlock> createState() => _MarkdownDetailsBlockState();
}

final class _MarkdownDetailsBlockState extends State<_MarkdownDetailsBlock> {
  /// Open state used only when no [MarkdownController] owns it.
  late bool _uncontrolledIsOpen;

  @override
  void initState() {
    super.initState();
    _uncontrolledIsOpen = widget.node.initiallyOpen;
    final MarkdownController? controller = widget.renderContext.controller;
    if (controller != null) {
      registerControllerDetailsBlock(controller, widget.node.blockId, context);
    }
  }

  @override
  void didUpdateWidget(_MarkdownDetailsBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    final MarkdownController? oldController =
        oldWidget.renderContext.controller;
    final MarkdownController? controller = widget.renderContext.controller;
    final bool idChanged = oldWidget.node.blockId != widget.node.blockId;
    if (!identical(oldController, controller) || idChanged) {
      if (oldController != null) {
        unregisterControllerDetailsBlock(
          oldController,
          oldWidget.node.blockId,
          context,
        );
      }
      if (controller != null) {
        registerControllerDetailsBlock(
          controller,
          widget.node.blockId,
          context,
        );
      }
    }
    if (controller == null &&
        (idChanged ||
            oldWidget.node.initiallyOpen != widget.node.initiallyOpen)) {
      _uncontrolledIsOpen = widget.node.initiallyOpen;
    }
  }

  @override
  void dispose() {
    final MarkdownController? controller = widget.renderContext.controller;
    if (controller != null) {
      unregisterControllerDetailsBlock(
        controller,
        widget.node.blockId,
        context,
      );
    }
    super.dispose();
  }

  bool get _isOpen {
    final MarkdownController? controller = widget.renderContext.controller;
    return controller != null
        ? resolveControllerDetailsNodeOpen(controller, widget.node)
        : _uncontrolledIsOpen;
  }

  void _toggle() {
    final MarkdownController? controller = widget.renderContext.controller;
    if (controller != null) {
      controller.setDetailsOpen(widget.node.blockId, !_isOpen);
      return;
    }
    setState(() {
      _uncontrolledIsOpen = !_uncontrolledIsOpen;
    });
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownThemeData theme = widget.renderContext.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final bool isOpen = _isOpen;
    final TextDirection textDir =
        widget.renderContext.environment?.textDirection ??
        Directionality.maybeOf(context) ??
        TextDirection.ltr;
    final bool useFallbackDetailsLabel =
        widget.renderContext.resolveHtml &&
        !rawDetailsHasSummaryElement(widget.node);
    final List<MarkdownInlineNode> summaryNodes = useFallbackDetailsLabel
        ? const <MarkdownInlineNode>[TextNode('Details')]
        : (widget.node.summaryInlines.isNotEmpty
              ? widget.node.summaryInlines
              : <MarkdownInlineNode>[TextNode(widget.node.summary)]);
    final String summarySemanticLabel = useFallbackDetailsLabel
        ? 'Details'
        : widget.node.summary;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
        border: Border.all(color: theme.border, width: chrome.cardBorderWidth),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          MarkdownInteractiveAction(
            onActivate: _toggle,
            semanticLabel: summarySemanticLabel,
            expanded: isOpen,
            focusBorderColor: theme.accent,
            focusBorderWidth: chrome.focusBorderWidth,
            borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
            child: Padding(
              padding:
                  chrome.detailsSummaryPaddingHorizontal == 12.0 &&
                      chrome.detailsSummaryPaddingVertical == 10.0
                  ? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0)
                  : EdgeInsets.symmetric(
                      horizontal: chrome.detailsSummaryPaddingHorizontal,
                      vertical: chrome.detailsSummaryPaddingVertical,
                    ),
              child: MarkdownBaselineLeaderRow(
                children: <Widget>[
                  SelectionContainer.disabled(
                    child: ExcludeSemantics(
                      child: SizedBox(
                        width: chrome.detailsChevronWidth,
                        child: Text(
                          isOpen
                              ? '▾'
                              : (textDir == TextDirection.rtl ? '◂' : '▸'),
                          style: theme
                              .bodyTextStyle(color: theme.muted)
                              .copyWith(
                                fontWeight: FontWeight.w700,
                                height: 1.0,
                              ),
                        ),
                      ),
                    ),
                  ),
                  chrome.detailsChevronGap == 4.0
                      ? const SizedBox(width: 4.0)
                      : SizedBox(width: chrome.detailsChevronGap),
                  Expanded(
                    child: buildFastOrRichInlineText(
                      context,
                      nodes: summaryNodes,
                      baseStyle: theme.bodyTextStyle().copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      theme: theme,
                      delegates: widget.renderContext.delegates,
                      urlPolicy: widget.renderContext.urlPolicy,
                      controller: widget.renderContext.controller,
                      remoteImagesApproved:
                          widget.renderContext.remoteImagesApproved,
                      onRequestLoadRemoteImages:
                          widget.renderContext.onRequestLoadRemoteImages,
                      environment: widget.renderContext.environment
                          ?.withSelectionMouseCursor(SystemMouseCursors.click),
                      positionSpan: widget.renderContext.inlinePositionSpan,
                      resolveHtml: widget.renderContext.resolveHtml,
                      softBreakAsHardBreak:
                          widget.renderContext.softBreakAsHardBreak,
                      selectionToken: _selectionTokenOf(
                        widget.node,
                        widget.renderContext,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isOpen) ...<Widget>[
            Container(height: chrome.cardBorderWidth, color: theme.border),
            Padding(
              padding: chrome.detailsBodyPadding == 12.0
                  ? const EdgeInsets.all(12.0)
                  : EdgeInsets.all(chrome.detailsBodyPadding),
              child: _buildBlockColumn(
                context,
                widget.node.children,
                widget.renderContext,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Widget _buildAlignedBlock(
  BuildContext context,
  AlignedBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final TextAlign textAlign = _textAlignForTableAlignment(node.alignment);
  final CrossAxisAlignment crossAlign = _crossAxisForTextAlign(textAlign);
  final TextDirection? physicalDirection =
      node.alignment == TableAlignment.left ||
          node.alignment == TableAlignment.right
      ? TextDirection.ltr
      : null;
  final MarkdownBlockRenderContext alignedContext = renderContext.copyWith(
    textAlign: textAlign,
  );
  final Widget alignedWidget = SizedBox(
    width: double.infinity,
    child: _buildBlockColumn(
      context,
      node.children,
      alignedContext,
      crossAxisAlignment: crossAlign,
      textDirection: physicalDirection,
    ),
  );
  if (renderContext.resolveHtml && renderContext.controller != null) {
    final String? anchorId = rawAlignedAnchorId(node);
    if (anchorId != null && anchorId.isNotEmpty) {
      return MarkdownAnchorTarget(
        slugs: <String>[anchorId],
        controller: renderContext.controller,
        child: alignedWidget,
      );
    }
  }
  return alignedWidget;
}

Widget _buildFigureBlock(
  BuildContext context,
  FigureBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  final MarkdownBlockRenderContext figureContext = renderContext.copyWith(
    textAlign: TextAlign.center,
  );
  final List<MarkdownInlineNode> captionNodes = node.captionInlines.isNotEmpty
      ? node.captionInlines
      : (node.caption != null && node.caption!.isNotEmpty
            ? <MarkdownInlineNode>[TextNode(node.caption!)]
            : const <MarkdownInlineNode>[]);

  return Container(
    width: double.infinity,
    padding: chrome.figurePadding == 12.0
        ? const EdgeInsets.all(12.0)
        : EdgeInsets.all(chrome.figurePadding),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
      border: Border.all(color: theme.border, width: chrome.cardBorderWidth),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _buildBlockColumn(
          context,
          node.children,
          figureContext,
          crossAxisAlignment: CrossAxisAlignment.center,
        ),
        if (captionNodes.isNotEmpty) ...<Widget>[
          chrome.figureCaptionTopSpacing == 8.0
              ? const SizedBox(height: 8.0)
              : SizedBox(height: chrome.figureCaptionTopSpacing),
          buildFastOrRichInlineText(
            context,
            nodes: captionNodes,
            baseStyle: theme
                .bodyTextStyle(color: theme.muted)
                .copyWith(
                  fontSize: theme.fontSize * chrome.figureCaptionFontScale,
                  fontStyle: FontStyle.italic,
                ),
            theme: theme,
            delegates: renderContext.delegates,
            urlPolicy: renderContext.urlPolicy,
            controller: renderContext.controller,
            textAlign: TextAlign.center,
            remoteImagesApproved: renderContext.remoteImagesApproved,
            onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
            environment: renderContext.environment,
            positionSpan: renderContext.inlinePositionSpan,
            resolveHtml: renderContext.resolveHtml,
            softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
            selectionToken: _selectionTokenOf(node, renderContext),
          ),
        ],
      ],
    ),
  );
}

Widget _buildMathBlock(
  BuildContext context,
  MathBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownMathBlockBuilder? builder =
      renderContext.delegates.mathBlockBuilder;
  if (builder != null) {
    return Builder(
      builder: (BuildContext scopedContext) => builder(scopedContext, node),
    );
  }
  if (renderContext.delegates.enableBuiltInMath) {
    return buildBuiltInMathBlockWidget(
      context: context,
      node: node,
      theme: renderContext.theme,
      delegates: renderContext.delegates,
      urlPolicy: renderContext.urlPolicy,
      hasAncestorSelection:
          renderContext.environment?.selectionRegistrar != null,
    );
  }
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  return Semantics(
    container: true,
    label: 'Display math: ${node.latex}',
    excludeSemantics: true,
    child: Container(
      width: double.infinity,
      padding:
          chrome.mathBlockPaddingHorizontal == 14.0 &&
              chrome.mathBlockPaddingVertical == 12.0
          ? const EdgeInsets.symmetric(horizontal: 14.0, vertical: 12.0)
          : EdgeInsets.symmetric(
              horizontal: chrome.mathBlockPaddingHorizontal,
              vertical: chrome.mathBlockPaddingVertical,
            ),
      decoration: BoxDecoration(
        color: theme.codeBackground.withValues(
          alpha: chrome.mathBlockBackgroundAlpha,
        ),
        borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
        border: Border.all(color: theme.border, width: chrome.cardBorderWidth),
      ),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: MarkdownRichText(
            node.latex,
            style: theme.codeTextStyle().copyWith(fontStyle: FontStyle.italic),
          ),
        ),
      ),
    ),
  );
}

Widget _buildDefinitionList(
  BuildContext context,
  DefinitionListNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final List<DefinitionGroup> groups = node.groups;
  if (groups.isEmpty) {
    return const SizedBox.shrink();
  }
  final MarkdownBlockRenderContext effectiveContext = _ensureNestedInsetContext(
    context,
    node,
    renderContext,
  );
  final MarkdownThemeData theme = effectiveContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final EdgeInsetsDirectional indentPadding =
      bm.definitionIndent == 16.0 && bm.definitionTopSpacing == 4.0
      ? _defaultDefinitionIndent
      : EdgeInsetsDirectional.only(
          start: bm.definitionIndent,
          top: bm.definitionTopSpacing,
        );
  final EdgeInsetsDirectional contentPadding =
      bm.definitionContentPaddingStart == 10.0
      ? _defaultDefinitionContentPadding
      : EdgeInsetsDirectional.only(start: bm.definitionContentPaddingStart);
  final Object? selectionToken = _selectionTokenOf(node, effectiveContext);

  final MarkdownDefinitionListBuilder? builder =
      effectiveContext.delegates.definitionListBuilder;
  if (builder != null) {
    final Widget customDefList = builder(context, node, <Widget>[
      for (final DefinitionGroup group in groups)
        _buildDefinitionGroup(
          context,
          group,
          effectiveContext,
          indentPadding,
          contentPadding,
          selectionToken,
        ),
    ]);
    if (effectiveContext.nestedInsetMemo == null) {
      return customDefList;
    }
    return _maybeWrapNestedContainerOverflow(
      context,
      node,
      effectiveContext,
      ownInset: containerOwnHorizontalInset(
        node,
        theme,
        theme.fontSize,
        TextScaler.noScaling,
      ),
      child: customDefList,
    );
  }

  final Widget listWidget = Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      for (int g = 0; g < groups.length; g++)
        Padding(
          padding: EdgeInsets.only(
            bottom: g == groups.length - 1 ? 0.0 : bm.definitionGroupSpacing,
          ),
          child: _buildDefinitionGroup(
            context,
            groups[g],
            effectiveContext,
            indentPadding,
            contentPadding,
            selectionToken,
          ),
        ),
    ],
  );
  if (effectiveContext.nestedInsetMemo == null) {
    return listWidget;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: containerOwnHorizontalInset(
      node,
      theme,
      theme.fontSize,
      TextScaler.noScaling,
    ),
    child: listWidget,
  );
}

Widget _buildDefinitionGroup(
  BuildContext context,
  DefinitionGroup group,
  MarkdownBlockRenderContext renderContext,
  EdgeInsetsDirectional indentPadding,
  EdgeInsetsDirectional contentPadding,
  Object? selectionToken,
) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      buildFastOrRichInlineText(
        context,
        nodes: group.term,
        baseStyle: theme.bodyTextStyle().copyWith(fontWeight: FontWeight.w700),
        theme: theme,
        delegates: renderContext.delegates,
        urlPolicy: renderContext.urlPolicy,
        controller: renderContext.controller,
        remoteImagesApproved: renderContext.remoteImagesApproved,
        onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
        environment: renderContext.environment,
        positionSpan: renderContext.inlinePositionSpan,
        resolveHtml: renderContext.resolveHtml,
        softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
        selectionToken: selectionToken,
      ),
      for (final List<MarkdownBlockNode> def in group.definitions)
        Padding(
          padding: indentPadding,
          child: Container(
            padding: contentPadding,
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(
                  color: theme.border,
                  width: bm.definitionBarWidth,
                ),
              ),
            ),
            child: _buildBlockColumn(context, def, renderContext),
          ),
        ),
    ],
  );
}

Widget _buildFootnoteSection(
  BuildContext context,
  FootnoteSectionNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final List<FootnoteDefinitionNode> definitions = node.definitions;
  if (definitions.isEmpty) {
    return const SizedBox.shrink();
  }
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownThemeData noteTheme = theme.copyWith(
    foreground: theme.effectiveFootnoteForeground,
    codeForeground: theme.codeForeground ?? theme.foreground,
    fontSize: theme.fontSize * bm.footnoteFontScale,
  );
  final MarkdownBlockRenderContext noteContext = renderContext.copyWith(
    theme: noteTheme,
  );
  final MarkdownFootnoteSectionBuilder? builder =
      renderContext.delegates.footnoteSectionBuilder;
  if (builder != null) {
    return builder(context, node, <Widget>[
      for (final FootnoteDefinitionNode definition in definitions)
        _buildFootnoteNote(
          context,
          definition,
          renderContext,
          noteTheme,
          noteContext,
        ),
    ]);
  }
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      Padding(
        padding:
            bm.footnoteRuleTopPadding == 8.0 &&
                bm.footnoteRuleBottomPadding == 10.0
            ? const EdgeInsets.only(top: 8.0, bottom: 10.0)
            : EdgeInsets.only(
                top: bm.footnoteRuleTopPadding,
                bottom: bm.footnoteRuleBottomPadding,
              ),
        child: Container(height: bm.footnoteRuleThickness, color: theme.border),
      ),
      for (int i = 0; i < definitions.length; i++)
        Padding(
          padding: EdgeInsets.only(
            bottom: i == definitions.length - 1 ? 0.0 : bm.footnoteItemSpacing,
          ),
          child: _buildFootnoteNote(
            context,
            definitions[i],
            renderContext,
            noteTheme,
            noteContext,
          ),
        ),
    ],
  );
}

Widget _buildFootnoteNote(
  BuildContext context,
  FootnoteDefinitionNode definition,
  MarkdownBlockRenderContext renderContext,
  MarkdownThemeData noteTheme,
  MarkdownBlockRenderContext noteContext,
) => _wrapNestedBlockScope(
  renderContext,
  definition,
  _buildFootnoteDefinition(
    context,
    definition,
    renderContext,
    noteThemeOverride: noteTheme,
    noteContextOverride: noteContext,
  ),
);

Widget _buildFootnoteDefinition(
  BuildContext context,
  FootnoteDefinitionNode node,
  MarkdownBlockRenderContext renderContext, {
  MarkdownThemeData? noteThemeOverride,
  MarkdownBlockRenderContext? noteContextOverride,
}) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  final MarkdownThemeData noteTheme =
      noteThemeOverride ??
      theme.copyWith(
        foreground: theme.effectiveFootnoteForeground,
        codeForeground: theme.codeForeground ?? theme.foreground,
        fontSize: theme.fontSize * bm.footnoteFontScale,
      );
  final MarkdownBlockRenderContext noteContext =
      noteContextOverride ?? renderContext.copyWith(theme: noteTheme);
  final int backCount = node.referenceCount > 0 ? node.referenceCount : 1;

  void navigateBack(int occurrence) {
    final String suffix = occurrence > 1 ? '-$occurrence' : '';
    final String refSlug = 'fnref-${node.label}$suffix';
    final MarkdownController? ctrl = renderContext.controller;
    if (ctrl != null) {
      unawaited(ctrl.scrollToAnchor(refSlug, revealCollapsed: true));
    } else {
      renderContext.delegates.onTapLink?.call('#$refSlug', null);
    }
  }

  Widget buildBackLink(int occurrence) {
    final TextStyle arrowStyle = TextStyle(
      color: theme.effectiveLinkColor,
      fontSize: noteTheme.fontSize,
      fontWeight: FontWeight.w600,
      fontFamily: noteTheme.fontFamily,
      height: 1.0,
    );
    final Widget labelChild = occurrence == 1
        ? Text('↩\uFE0E', style: arrowStyle)
        : Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('↩\uFE0E', style: arrowStyle),
              MarkdownSuppressBaseline(
                child: Transform.translate(
                  offset: Offset(
                    0.0,
                    -noteTheme.fontSize * chrome.superscriptOffsetFactor,
                  ),
                  child: Text(
                    '$occurrence',
                    style: arrowStyle.copyWith(
                      fontSize:
                          noteTheme.fontSize * chrome.footnoteRefFontScale,
                    ),
                  ),
                ),
              ),
            ],
          );
    return SelectionContainer.disabled(
      child: MarkdownInteractiveAction(
        onActivate: () => navigateBack(occurrence),
        semanticLabel: occurrence == 1
            ? 'Back to footnote reference ${node.index}'
            : 'Back to footnote reference ${node.index}-$occurrence',
        focusBorderColor: theme.accent,
        focusBorderRadius: chrome.focusBorderRadius,
        focusBorderWidth: chrome.focusBorderWidth,
        child: labelChild,
      ),
    );
  }

  final MarkdownBlockNode? lastBlock = node.children.isNotEmpty
      ? node.children.last
      : null;
  final bool canInlineBackLinks =
      lastBlock is ParagraphNode && !_isStandaloneMediaParagraph(lastBlock);

  final Widget bodyContent;
  if (canInlineBackLinks) {
    final EdgeInsetsDirectional firstBacklinkPad =
        bm.footnoteFirstBacklinkGap == 5.0
        ? _defaultFirstBacklinkPadding
        : EdgeInsetsDirectional.only(start: bm.footnoteFirstBacklinkGap);
    final EdgeInsetsDirectional repeatBacklinkPad =
        bm.footnoteRepeatBacklinkGap == 6.0
        ? _defaultRepeatBacklinkPadding
        : EdgeInsetsDirectional.only(start: bm.footnoteRepeatBacklinkGap);
    final List<InlineSpan> trailingSpans = <InlineSpan>[
      for (int occ = 1; occ <= backCount; occ++)
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: Padding(
            padding: occ == 1 ? firstBacklinkPad : repeatBacklinkPad,
            child: buildBackLink(occ),
          ),
        ),
    ];
    final Widget trailingParagraph = _wrapNestedBlockScope(
      noteContext,
      lastBlock,
      buildFastOrRichInlineText(
        context,
        nodes: lastBlock.children,
        baseStyle: noteTheme.bodyTextStyle(),
        theme: noteTheme,
        delegates: noteContext.delegates,
        urlPolicy: noteContext.urlPolicy,
        controller: noteContext.controller,
        textAlign: noteContext.textAlign,
        remoteImagesApproved: noteContext.remoteImagesApproved,
        onRequestLoadRemoteImages: noteContext.onRequestLoadRemoteImages,
        environment: noteContext.environment,
        trailingSpans: trailingSpans,
        positionSpan: noteContext.inlinePositionSpan,
        resolveHtml: noteContext.resolveHtml,
        softBreakAsHardBreak: noteContext.softBreakAsHardBreak,
        selectionToken: _selectionTokenOf(lastBlock, noteContext),
      ),
    );
    if (node.children.length == 1) {
      bodyContent = trailingParagraph;
    } else {
      final List<MarkdownBlockNode> leadingBlocks = node.children.sublist(
        0,
        node.children.length - 1,
      );
      final bool hasVisibleLeading = leadingBlocks.any(
        (MarkdownBlockNode b) =>
            !_canBeVisuallyEmpty(b, false) ||
            !isVisuallyEmptyBlock(
              b,
              showFrontmatter: false,
              fallbackOptions: noteContext.documentOptions,
            ),
      );
      bodyContent = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (hasVisibleLeading)
            Padding(
              padding: EdgeInsets.only(
                bottom: noteTheme.blockSpacing * bm.nestedBlockSpacingFactor,
              ),
              child: _buildBlockColumn(context, leadingBlocks, noteContext),
            )
          else
            _buildBlockColumn(context, leadingBlocks, noteContext),
          trailingParagraph,
        ],
      );
    }
  } else {
    bodyContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _buildBlockColumn(context, node.children, noteContext),
        bm.footnoteTrailingWrapTopGap == 2.0
            ? const SizedBox(height: 2.0)
            : SizedBox(height: bm.footnoteTrailingWrapTopGap),
        Wrap(
          spacing: bm.footnoteRepeatBacklinkGap,
          children: <Widget>[
            for (int occ = 1; occ <= backCount; occ++) buildBackLink(occ),
          ],
        ),
      ],
    );
  }

  return MarkdownAnchorTarget(
    slugs: <String>['fn-${node.label}'],
    controller: renderContext.controller,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: bm.footnoteGutterWidth,
          child: _selectableUnlessRenderedCopy(
            renderContext,
            MarkdownRichText(
              '${node.index > 0 ? node.index : 1}.',
              textAlign: TextAlign.end,
              style: noteTheme.bodyTextStyle(color: theme.muted),
            ),
          ),
        ),
        bm.footnoteGutterGap == 8.0
            ? const SizedBox(width: 8.0)
            : SizedBox(width: bm.footnoteGutterGap),
        Expanded(child: bodyContent),
      ],
    ),
  );
}

/// Returns [child] excluded from selection when the copy text style is
/// rendered, whose text has no counterpart for this decoration, and [child]
/// itself otherwise.
Widget _selectableUnlessRenderedCopy(
  MarkdownBlockRenderContext renderContext,
  Widget child,
) => renderContext.renderOptions.copyTextStyle == MarkdownTextStyle.rendered
    ? SelectionContainer.disabled(child: child)
    : child;

bool _isStandaloneMediaParagraph(ParagraphNode node) {
  if (node.children.length != 1) {
    return false;
  }
  final MarkdownInlineNode single = node.children.first;
  return single is ImageNode || single is PictureInlineNode;
}

/// Builds a block resolved directly inside an HTML block. A heading there
/// keeps its anchor registration and takes the enclosing HTML block's
/// top-level status for [MarkdownHeadingSemantics.topLevel].
Widget _buildHtmlChildBlock(
  BuildContext context,
  MarkdownBlockNode block,
  MarkdownBlockRenderContext renderContext, {
  required bool emitTopLevelSemantics,
}) {
  final MarkdownBlockRenderContext childContext =
      !renderContext.resolveHtml && renderContext.nestedBlockWrap != 0
      ? renderContext.withSuppressNestedBlockScope()
      : renderContext;
  if (block is HeadingNode) {
    return _wrapNestedBlockScope(
      childContext,
      block,
      _buildHeading(
        context,
        block,
        childContext,
        isTopLevel: false,
        emitTopLevelSemantics: emitTopLevelSemantics,
      ),
    );
  }
  return buildMarkdownBlockWidget(context, block, childContext);
}

Widget _buildHtmlBlockEntry(
  BuildContext context,
  HtmlBlockEntry entry,
  MarkdownBlockRenderContext renderContext, {
  required Object? captionSelectionToken,
  bool emitTopLevelSemantics = false,
}) {
  final Widget blockWidget = _buildHtmlChildBlock(
    context,
    entry.block,
    renderContext,
    emitTopLevelSemantics: emitTopLevelSemantics,
  );
  final List<MarkdownInlineNode>? caption = entry.tableCaption;
  if (entry.block is TableNode && caption != null && caption.isNotEmpty) {
    final MarkdownThemeData theme = renderContext.theme;
    final MarkdownTableMetrics tm = theme.tableMetrics;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: tm.captionBottomSpacing == 6.0
              ? const EdgeInsets.only(bottom: 6.0)
              : EdgeInsets.only(bottom: tm.captionBottomSpacing),
          child: buildFastOrRichInlineText(
            context,
            nodes: caption,
            baseStyle: theme
                .bodyTextStyle(color: theme.muted)
                .copyWith(fontSize: theme.fontSize * tm.captionFontScale),
            theme: theme,
            delegates: renderContext.delegates,
            urlPolicy: renderContext.urlPolicy,
            controller: renderContext.controller,
            textAlign: TextAlign.center,
            remoteImagesApproved: renderContext.remoteImagesApproved,
            onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
            environment: renderContext.environment,
            positionSpan: renderContext.inlinePositionSpan,
            resolveHtml: renderContext.resolveHtml,
            selectionToken: captionSelectionToken,
          ),
        ),
        blockWidget,
      ],
    );
  }
  return blockWidget;
}

Widget _buildHtmlBlockFallback(
  BuildContext context,
  HtmlBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  bool emitTopLevelSemantics = false,
}) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownBuilderDelegates delegates = renderContext.delegates;
  final MarkdownBlockRenderContext htmlRenderContext =
      (!delegates.buildersReadPositionsLate &&
          hasInlineConsumerBuilders(delegates))
      ? renderContext.withInlinePositionSpan(node.span)
      : renderContext;
  final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
    node,
    fallbackOptions: renderContext.documentOptions,
  );
  final List<HtmlBlockEntry>? captionedEntries = fragment.entries;
  if (captionedEntries != null) {
    final Object? captionSelectionToken = _selectionTokenOf(
      node,
      renderContext,
    );
    if (captionedEntries.length == 1) {
      return _buildHtmlBlockEntry(
        context,
        captionedEntries.first,
        htmlRenderContext,
        captionSelectionToken: captionSelectionToken,
        emitTopLevelSemantics: emitTopLevelSemantics,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < captionedEntries.length; i++)
          i < captionedEntries.length - 1
              ? Padding(
                  padding: EdgeInsets.only(bottom: theme.blockSpacing),
                  child: _buildHtmlBlockEntry(
                    context,
                    captionedEntries[i],
                    htmlRenderContext,
                    captionSelectionToken: captionSelectionToken,
                    emitTopLevelSemantics: emitTopLevelSemantics,
                  ),
                )
              : _buildHtmlBlockEntry(
                  context,
                  captionedEntries[i],
                  htmlRenderContext,
                  captionSelectionToken: captionSelectionToken,
                  emitTopLevelSemantics: emitTopLevelSemantics,
                ),
      ],
    );
  }
  final List<MarkdownBlockNode> blocks = fragment.blocks;
  if (blocks.isNotEmpty) {
    if (blocks.length == 1) {
      return _buildHtmlChildBlock(
        context,
        blocks.first,
        htmlRenderContext,
        emitTopLevelSemantics: emitTopLevelSemantics,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < blocks.length; i++)
          i < blocks.length - 1
              ? Padding(
                  padding: EdgeInsets.only(bottom: theme.blockSpacing),
                  child: _buildHtmlChildBlock(
                    context,
                    blocks[i],
                    htmlRenderContext,
                    emitTopLevelSemantics: emitTopLevelSemantics,
                  ),
                )
              : _buildHtmlChildBlock(
                  context,
                  blocks[i],
                  htmlRenderContext,
                  emitTopLevelSemantics: emitTopLevelSemantics,
                ),
      ],
    );
  }
  final String plain = fragment.fallbackPlainText;
  if (plain.isEmpty) {
    return const SizedBox.shrink();
  }
  return MarkdownRichText(
    plain,
    style: theme.bodyTextStyle(color: theme.muted),
  );
}

TextAlign _textAlignForTableAlignment(TableAlignment alignment) {
  switch (alignment) {
    case TableAlignment.none:
      return TextAlign.start;
    case TableAlignment.left:
      return TextAlign.left;
    case TableAlignment.center:
      return TextAlign.center;
    case TableAlignment.right:
      return TextAlign.right;
  }
}

AlignmentGeometry _boxAlignmentForTableAlignment(TableAlignment alignment) {
  switch (alignment) {
    case TableAlignment.none:
      return AlignmentDirectional.centerStart;
    case TableAlignment.left:
      return Alignment.centerLeft;
    case TableAlignment.center:
      return Alignment.center;
    case TableAlignment.right:
      return Alignment.centerRight;
  }
}

CrossAxisAlignment _crossAxisForTextAlign(TextAlign align) {
  switch (align) {
    case TextAlign.center:
      return CrossAxisAlignment.center;
    case TextAlign.right:
    case TextAlign.end:
      return CrossAxisAlignment.end;
    case TextAlign.left:
    case TextAlign.start:
    case TextAlign.justify:
      return CrossAxisAlignment.start;
  }
}

/// Physical placement for an image whose `align` attribute [floatSideOf]
/// reads as a float side, or `null` for any other value so the paragraph's
/// text alignment applies.
///
/// `align="center"` is not a float: an enclosing `<p align="center">` centres
/// the image through the text alignment.
Alignment? _floatAlignment(String? align) => switch (floatSideOf(align)) {
  MarkdownFloatSide.left => Alignment.centerLeft,
  MarkdownFloatSide.right => Alignment.centerRight,
  null => null,
};

AlignmentGeometry _alignmentForTextAlign(TextAlign align) {
  switch (align) {
    case TextAlign.center:
      return Alignment.center;
    case TextAlign.right:
      return Alignment.centerRight;
    case TextAlign.end:
      return AlignmentDirectional.centerEnd;
    case TextAlign.left:
      return Alignment.centerLeft;
    case TextAlign.start:
    case TextAlign.justify:
      return AlignmentDirectional.centerStart;
  }
}

/// Returns whether [block] invokes any custom consumer node builder that may
/// read `node.span` directly when
/// [MarkdownBuilderDelegates.buildersReadPositionsLate] is `false`.
bool blockUsesConsumerPositionBuilder(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates,
) {
  if (delegates.buildersReadPositionsLate ||
      !hasConsumerNodeBuilders(delegates)) {
    return false;
  }
  return _blockUsesConsumerBuilder(block, delegates);
}

bool _blockUsesConsumerBuilder(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates,
) {
  switch (block) {
    case FrontmatterNode():
      return delegates.frontmatterBuilder != null;
    case ThematicBreakNode():
      return false;
    case CodeBlockNode():
      return delegates.codeBlockBuilder != null ||
          delegates.diagramBuilder != null;
    case MathBlockNode():
      return delegates.mathBlockBuilder != null;
    case HeadingNode():
      return _inlinesUseConsumerBuilder(block.children, delegates);
    case ParagraphNode():
      return _inlinesUseConsumerBuilder(block.children, delegates);
    case BlockQuoteNode():
      return _blocksUseConsumerBuilder(block.children, delegates);
    case AlertNode():
      return delegates.alertBuilder != null ||
          _blocksUseConsumerBuilder(block.children, delegates);
    case AlignedBlockNode():
      return _blocksUseConsumerBuilder(block.children, delegates);
    case ListItemNode():
      return _blocksUseConsumerBuilder(block.children, delegates);
    case FootnoteDefinitionNode():
      return _blocksUseConsumerBuilder(block.children, delegates);
    case ListNode():
      for (final ListItemNode item in block.items) {
        if (_blocksUseConsumerBuilder(item.children, delegates)) {
          return true;
        }
      }
      return false;
    case TableNode():
      if (_tableRowUsesConsumerBuilder(block.headers, delegates)) {
        return true;
      }
      for (final List<TableCellNode> row in block.rows) {
        if (_tableRowUsesConsumerBuilder(row, delegates)) {
          return true;
        }
      }
      return false;
    case DetailsBlockNode():
      return _inlinesUseConsumerBuilder(block.summaryInlines, delegates) ||
          _blocksUseConsumerBuilder(block.children, delegates);
    case FigureBlockNode():
      return _inlinesUseConsumerBuilder(block.captionInlines, delegates) ||
          _blocksUseConsumerBuilder(block.children, delegates);
    case DefinitionListNode():
      if (delegates.definitionListBuilder != null) {
        return true;
      }
      for (final DefinitionGroup group in block.groups) {
        if (_inlinesUseConsumerBuilder(group.term, delegates)) {
          return true;
        }
        for (final List<MarkdownBlockNode> def in group.definitions) {
          if (_blocksUseConsumerBuilder(def, delegates)) {
            return true;
          }
        }
      }
      return false;
    case FootnoteSectionNode():
      if (delegates.footnoteSectionBuilder != null) {
        return true;
      }
      for (final FootnoteDefinitionNode def in block.definitions) {
        if (_blocksUseConsumerBuilder(def.children, delegates)) {
          return true;
        }
      }
      return false;
    case HtmlBlockNode():
      final String lit = block.literal;
      return (delegates.hasImageBuilder &&
              (_containsAsciiIgnoreCase(lit, '<img') ||
                  _containsAsciiIgnoreCase(lit, '<picture'))) ||
          ((delegates.codeBlockBuilder != null ||
                  delegates.diagramBuilder != null) &&
              _containsAsciiIgnoreCase(lit, '<pre')) ||
          (delegates.abbrBuilder != null &&
              _containsAsciiIgnoreCase(lit, '<abbr'));
  }
}

bool _blocksUseConsumerBuilder(
  List<MarkdownBlockNode> blocks,
  MarkdownBuilderDelegates delegates,
) {
  for (final MarkdownBlockNode block in blocks) {
    if (_blockUsesConsumerBuilder(block, delegates)) {
      return true;
    }
  }
  return false;
}

bool _tableRowUsesConsumerBuilder(
  List<TableCellNode> cells,
  MarkdownBuilderDelegates delegates,
) {
  for (final TableCellNode cell in cells) {
    if (_inlinesUseConsumerBuilder(cell.children, delegates)) {
      return true;
    }
  }
  return false;
}

bool _inlinesUseConsumerBuilder(
  List<MarkdownInlineNode> inlines,
  MarkdownBuilderDelegates delegates,
) {
  for (final MarkdownInlineNode inline in inlines) {
    final bool uses = switch (inline) {
      TextNode() => false,
      SoftBreakNode() => false,
      HardBreakNode() => false,
      InlineBreakNode() => false,
      CodeSpanNode() => false,
      FootnoteRefNode() => false,
      AnchorInlineNode() => false,
      ImageNode() => delegates.hasImageBuilder,
      PictureInlineNode() => delegates.hasImageBuilder,
      MathInlineNode() => delegates.mathInlineBuilder != null,
      RawHtmlInlineNode() =>
        delegates.abbrBuilder != null &&
            _containsAsciiIgnoreCase(inline.html, '<abbr'),
      EmphasisNode() => _inlinesUseConsumerBuilder(inline.children, delegates),
      StrongNode() => _inlinesUseConsumerBuilder(inline.children, delegates),
      StrikethroughNode() => _inlinesUseConsumerBuilder(
        inline.children,
        delegates,
      ),
      HighlightNode() => _inlinesUseConsumerBuilder(inline.children, delegates),
      SubscriptNode() => _inlinesUseConsumerBuilder(inline.children, delegates),
      SuperscriptNode() => _inlinesUseConsumerBuilder(
        inline.children,
        delegates,
      ),
      LinkNode() => _inlinesUseConsumerBuilder(inline.children, delegates),
      KbdInlineNode() => _inlinesUseConsumerBuilder(inline.children, delegates),
      AbbrInlineNode() =>
        delegates.abbrBuilder != null ||
            _inlinesUseConsumerBuilder(inline.children, delegates),
    };
    if (uses) {
      return true;
    }
  }
  return false;
}

bool _containsAsciiIgnoreCase(String haystack, String lowerNeedle) {
  final int nLen = lowerNeedle.length;
  final int limit = haystack.length - nLen;
  if (nLen == 0) {
    return true;
  }
  if (limit < 0) {
    return false;
  }
  final int first = lowerNeedle.codeUnitAt(0);
  for (int i = 0; i <= limit; i++) {
    int cu = haystack.codeUnitAt(i);
    if (cu >= 0x41 && cu <= 0x5A) {
      cu += 0x20;
    }
    if (cu != first) {
      continue;
    }
    bool matched = true;
    for (int j = 1; j < nLen; j++) {
      int hcu = haystack.codeUnitAt(i + j);
      if (hcu >= 0x41 && hcu <= 0x5A) {
        hcu += 0x20;
      }
      if (hcu != lowerNeedle.codeUnitAt(j)) {
        matched = false;
        break;
      }
    }
    if (matched) {
      return true;
    }
  }
  return false;
}
