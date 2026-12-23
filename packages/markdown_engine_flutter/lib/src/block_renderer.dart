import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Float64List, Int32List;

import 'package:flutter/foundation.dart'
    show ValueListenable, immutable, listEquals;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin,
        RenderFlex,
        RenderObjectWithChildMixin,
        RenderProxyBox,
        SelectionRegistrar;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        FootnoteBackrefPlacement,
        HtmlInheritedContext,
        HtmlTableGrid,
        HtmlTablePlacedCell,
        HtmlWrapperEntry,
        HtmlWrapperKind,
        blockContentEqualsNoHash,
        detailsSummaryOf,
        footnoteBackrefLeadingSpace,
        footnoteBackrefPlacement,
        forEachActiveTableCell,
        forEachChildBlockList,
        forEachFigurePart,
        htmlBlockRestOmissions,
        htmlBlockResolutionOptions,
        htmlInheritedContextOf,
        htmlTableGrid,
        // The one owner of whether a footnote's list is an inline block,
        // shared with this builder.
        // ignore: invalid_use_of_internal_member
        isFootnoteInlineBlockList,
        rawAlignedAnchorId,
        rawHtmlBlockOptions,
        rawPreResolvedHtmlFragment,
        rawTableCellIsHtmlHeader,
        resolveHtmlBlockFragment,
        tableColumnCount,
        tableHasRowspan,
        tableHoldsBlocks;
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart'
    show firstStepDraws, inlinesDrawLine, isMermaidFence;
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart'
    show floatCountOf, floatSideOf, tableCellFloatCountOf;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        ResolvedHtmlFragment,
        htmlRestFollowsFragment,
        omissionsOfFragment,
        parseHtmlBlockFragment;
// ignore: implementation_imports
import 'package:markdown_engine/src/security.dart'
    show lowercasesAuthorIds, lowercasesAuthorIdsFor;

import 'block_anchor_registry.dart';
import 'block_gap.dart'
    show
        BlockEdge,
        BlockGapContext,
        blockEdgeChain,
        blockGap,
        listItemGapAfter,
        listUsesScalarItemGap;
import 'block_scope.dart';
import 'built_in_math.dart';
import 'built_in_mermaid.dart';
import 'code_tab_stops.dart' show applyMarkdownCodeTabStops;
import 'controller.dart';
import 'delegates.dart';
import 'design_values.dart';
import 'diagram_view.dart' show fencedBlockCopyText;
import 'fast_text.dart';
import 'find_text.dart' show findDrawingOf;
import 'float_flow.dart' show MarkdownFlowRoot;
import 'flow_padding.dart';
import 'inline_controls.dart' show InlineRunTables, MarkdownLinkFocus;
import 'inline_renderer.dart';
import 'link_resolver.dart' show resolveMarkdownLink;
import 'list_bullet.dart';
import 'render_options.dart';
import 'row_repaint.dart';
import 'table_span_layout.dart';
import 'text_layout.dart' show MarkdownTextLayout;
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
    this.adaptiveRowBoundaries = false,
    this.documentOptions,
    this.nestedInsetMemo,
    this.nestedInsetCheckedShallow = false,
    this.insideInlineList = false,
    this.detailsDisclosures,
    this.enclosingBlockLink,
    this.inheritedHeadingLevel,
    this.inheritedWrapperStyle,
    this.mountedWrapperAnchors,
    this.inFootnote = false,
    this.mayReceiveFloats = false,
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

  /// Whether author `id` and `name` attributes are lowercased under the active
  /// document's options (`resolveHtml` with [MarkdownSlugStyle.github]).
  bool get lowercaseAuthorIds {
    final MarkdownOptions? options = documentOptions;
    return options != null
        ? lowercasesAuthorIds(options)
        : lowercasesAuthorIdsFor(
            resolveHtml: resolveHtml,
            headingSlugStyle: headingSlugStyle,
          );
  }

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

  /// Whether each top-level row's padding may become the row's own repaint
  /// boundary (see [MarkdownRowPadding]), as in a reading `MarkdownView`.
  final bool adaptiveRowBoundaries;

  /// Active document's parse options, used as fallback when resolving
  /// manually constructed [HtmlBlockNode]s that carry no embedded parse
  /// options.
  final MarkdownOptions? documentOptions;

  /// The room the containers of the enclosing deep branch need, measured once
  /// at the branch's outermost container, or `null` outside a deep branch.
  final NestedInsetMemo? nestedInsetMemo;

  /// Whether an enclosing container has already verified that this subtree
  /// stays below the deep-nesting threshold, avoiding redundant descendant
  /// scans.
  final bool nestedInsetCheckedShallow;

  /// Whether the blocks are built inside a bullet list drawn as an inline
  /// block ([isFootnoteInlineBlockList]) of a deep branch.
  ///
  /// An inline block is as wide as its content, so a container in it cannot
  /// tell from the width it is given how much room its line has. The box of
  /// the outermost inline list decides that ([inlineListOverflowBox]): the
  /// containers below it give up end padding as anywhere else, once the width
  /// is less than their content takes, and mount no overflow box of their own.
  final bool insideInlineList;

  /// Open-state owner of the enclosing `<details>` branch when mounted, so
  /// shallow and deep edits share one disclosure map across threshold changes.
  final DetailsDisclosures? detailsDisclosures;

  /// Active enclosing HTML `<a>` wrapper already installed by an ancestor
  /// block's link target, or `null` when none is active.
  final HtmlWrapperEntry? enclosingBlockLink;

  /// Active HTML heading-group level (`1..6`) inherited from a split heading
  /// element, or `null` outside a heading group.
  final int? inheritedHeadingLevel;

  /// Inherited typographic wrapper merge (`fontWeight`, `fontStyle`, and
  /// `decoration` only; never `color`) from enclosing HTML inline wrappers, or
  /// `null` when none apply.
  final TextStyle? inheritedWrapperStyle;

  /// Anchor slugs already mounted by enclosing HTML wrapper elements so nested
  /// blocks do not duplicate [MarkdownAnchorTarget] registrations, or `null`
  /// when no enclosing wrapper carried anchors.
  final List<String>? mountedWrapperAnchors;

  /// Whether the blocks are built inside a footnote definition, at any depth,
  /// where a bullet list is an inline block ([isFootnoteInlineBlockList]).
  final bool inFootnote;

  /// Whether the blocks may receive floats: they lie inside a block that
  /// holds a floated image, or in a row within reach after a row that holds
  /// one (`maxFloatReachRows`). Their paragraphs, headings and quotes are
  /// built to lay their lines out beside floats, and their containers to
  /// carry floats on to the blocks inside and after them.
  final bool mayReceiveFloats;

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
    MarkdownRenderEnvironment? environment,
    bool? inFootnote,
    bool? mayReceiveFloats,
    bool? insideInlineList,
  }) {
    final MarkdownThemeData nextTheme = theme ?? this.theme;
    final MarkdownRenderEnvironment? nextEnvironment =
        environment ?? this.environment;
    final TextStyle? nextBodyStyle =
        resolvedBodyStyle ??
        (theme != null && nextEnvironment != null
            ? nextEnvironment.resolveTextStyle(nextTheme.bodyTextStyle())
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
      environment: nextEnvironment,
      resolvedBodyStyle: nextBodyStyle,
      spanRoot: spanRoot,
      suppressNestedBlockScope: suppressNestedBlockScope,
      inlinePositionSpan: inlinePositionSpan,
      softBreakAsHardBreak: softBreakAsHardBreak,
      blockAnchors: blockAnchors,
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList ?? this.insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote ?? this.inFootnote,
      mayReceiveFloats: mayReceiveFloats ?? this.mayReceiveFloats,
    );
  }

  /// Returns a derived context carrying inherited HTML wrapper and
  /// heading-group state for descendant blocks.
  MarkdownBlockRenderContext withHtmlInherited({
    required HtmlWrapperEntry? enclosingBlockLink,
    required int? inheritedHeadingLevel,
    required TextStyle? inheritedWrapperStyle,
    required List<String>? mountedWrapperAnchors,
  }) {
    if (this.enclosingBlockLink == enclosingBlockLink &&
        this.inheritedHeadingLevel == inheritedHeadingLevel &&
        this.inheritedWrapperStyle == inheritedWrapperStyle &&
        identical(this.mountedWrapperAnchors, mountedWrapperAnchors)) {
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
    );
  }

  /// Returns a derived context carrying [memo] for a deeply nested container
  /// subtree.
  MarkdownBlockRenderContext withNestedInsetMemo(NestedInsetMemo memo) {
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: memo,
      nestedInsetCheckedShallow: false,
      insideInlineList: insideInlineList,
      detailsDisclosures: memo.disclosures ?? detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
    );
  }

  /// Returns a derived context whose containers neither scan for deep nesting
  /// nor scroll or yield insets of their own, because the subtree is shallow.
  /// The derived context carries no [nestedInsetMemo].
  MarkdownBlockRenderContext withShallowNestedSubtree() {
    if (nestedInsetCheckedShallow) {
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: null,
      nestedInsetCheckedShallow: true,
      insideInlineList: insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
    );
  }

  /// Returns a derived context carrying [disclosures] for an enclosing
  /// `<details>` branch.
  MarkdownBlockRenderContext withDetailsDisclosures(
    DetailsDisclosures disclosures,
  ) {
    if (identical(detailsDisclosures, disclosures)) {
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList,
      detailsDisclosures: disclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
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
      adaptiveRowBoundaries: adaptiveRowBoundaries,
      documentOptions: documentOptions,
      nestedInsetMemo: nestedInsetMemo,
      nestedInsetCheckedShallow: nestedInsetCheckedShallow,
      insideInlineList: insideInlineList,
      detailsDisclosures: detailsDisclosures,
      enclosingBlockLink: enclosingBlockLink,
      inheritedHeadingLevel: inheritedHeadingLevel,
      inheritedWrapperStyle: inheritedWrapperStyle,
      mountedWrapperAnchors: mountedWrapperAnchors,
      inFootnote: inFootnote,
      mayReceiveFloats: mayReceiveFloats,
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
          adaptiveRowBoundaries == other.adaptiveRowBoundaries &&
          documentOptions == other.documentOptions &&
          (nestedInsetMemo != null) == (other.nestedInsetMemo != null) &&
          nestedInsetCheckedShallow == other.nestedInsetCheckedShallow &&
          insideInlineList == other.insideInlineList &&
          identical(detailsDisclosures, other.detailsDisclosures) &&
          enclosingBlockLink == other.enclosingBlockLink &&
          inheritedHeadingLevel == other.inheritedHeadingLevel &&
          inheritedWrapperStyle == other.inheritedWrapperStyle &&
          listEquals(mountedWrapperAnchors, other.mountedWrapperAnchors) &&
          inFootnote == other.inFootnote &&
          mayReceiveFloats == other.mayReceiveFloats;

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
      adaptiveRowBoundaries,
      documentOptions,
      nestedInsetMemo != null,
      nestedInsetCheckedShallow,
      insideInlineList,
      detailsDisclosures,
      enclosingBlockLink,
      inheritedHeadingLevel,
      inheritedWrapperStyle,
      mountedWrapperAnchors == null
          ? 0
          : Object.hashAll(mountedWrapperAnchors!),
      inFootnote,
      mayReceiveFloats,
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
    } else if (widget.renderContext.blockController != null &&
        findDrawingOf(oldWidget.renderContext.delegates) !=
            findDrawingOf(widget.renderContext.delegates)) {
      recordFindDrawing(
        widget.renderContext.blockController!,
        findDrawingOf(widget.renderContext.delegates),
      );
    }
    final MarkdownController? controller = widget.renderContext.blockController;
    if (controller != null &&
        oldWidget.renderContext.theme != widget.renderContext.theme) {
      markdownBlockAppearanceChanged(controller, widget.node.blockId);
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
    recordFindDrawing(
      controller,
      findDrawingOf(widget.renderContext.delegates),
    );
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

/// What one block above a split row gives the row's layout: a list's
/// [MarkdownListRowPlan] or a container's [MarkdownContainerRowPlan].
abstract interface class MarkdownRowPlanLink {
  /// Whether [other] gives the rows under its block exactly the layout this
  /// link gives.
  bool sameLayoutAs(MarkdownRowPlanLink other);
}

/// Layout facts one list shares across all of its item rows.
///
/// A virtualized list builds its items one at a time, so the facts
/// [_buildList] computes once per list are computed once per plan instead and
/// handed to every item through [buildMarkdownListItemRow].
final class MarkdownListRowPlan implements MarkdownRowPlanLink {
  MarkdownListRowPlan._(
    this._perItemGaps, {
    required this.env,
    required this.markerStyle,
    required this.orderedWidth,
    required this.markerGapBox,
    required this.sharedShape,
    required this.itemGap,
    required this.ordered,
    required this.tight,
    required this.start,
    required this.delimiter,
    required this.listDepth,
    required this.inheritedContext,
    required this.anchorFirstItemId,
    required this.headingRuleLastItemId,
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
    final double scalarGap = _listItemGap(node, lm);
    List<double>? perItemGaps;
    if (node.items.length > 1 &&
        !listUsesScalarItemGap(
          node,
          fallbackOptions: renderContext.documentOptions,
        )) {
      final List<double> computed = List<double>.generate(
        node.items.length - 1,
        (int i) => listItemGapAfter(
          node,
          i,
          theme,
          fallbackOptions: renderContext.documentOptions,
        ),
        growable: false,
      );
      bool allEqualScalar = true;
      for (int i = 0; i < computed.length; i++) {
        if (computed[i] != scalarGap) {
          allEqualScalar = false;
          break;
        }
      }
      if (!allEqualScalar) {
        perItemGaps = computed;
      }
    }
    final HtmlInheritedContext? rawInherited = htmlInheritedContextOf(node);
    final HtmlInheritedContext? inheritedContext =
        rawInherited != null && !rawInherited.isEmpty ? rawInherited : null;
    final String? anchorFirstItemId =
        inheritedContext != null &&
            node.items.isNotEmpty &&
            _hasWrapperAnchor(inheritedContext.wrappers)
        ? node.items.first.blockId
        : null;
    final String? headingRuleLastItemId =
        inheritedContext != null &&
            inheritedContext.endsHeadingGroup &&
            inheritedContext.headingLevel != null &&
            node.items.isNotEmpty
        ? node.items.last.blockId
        : null;
    return MarkdownListRowPlan._(
      perItemGaps,
      env: env,
      markerStyle: markerStyle,
      orderedWidth: _listOrderedMarkerWidth(node, lm, env, theme),
      markerGapBox: _listMarkerGapBox(lm, theme),
      sharedShape: node.ordered
          ? null
          : bulletShapeForDepth(renderContext.listDepth),
      itemGap: scalarGap,
      ordered: node.ordered,
      tight: node.tight,
      start: node.start,
      delimiter: node.delimiter,
      listDepth: renderContext.listDepth,
      inheritedContext: inheritedContext,
      anchorFirstItemId: anchorFirstItemId,
      headingRuleLastItemId: headingRuleLastItemId,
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

  /// Marker shape of an unordered list at this nesting depth, `null` for an
  /// ordered list.
  final MarkdownBulletShape? sharedShape;

  /// Uniform vertical gap between consecutive items on the scalar fast path.
  final double itemGap;

  final List<double>? _perItemGaps;

  /// Whether this plan stores a per-index gap list rather than relying on the
  /// scalar [itemGap] alone.
  bool get hasPerItemGaps => _perItemGaps != null;

  /// Vertical gap after item [index] (`0 <= index < items.length - 1`).
  double itemGapAfter(int index) =>
      _perItemGaps != null ? _perItemGaps[index] : itemGap;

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

  /// Inherited HTML wrapper and heading-group context bound to the list, or
  /// `null` when none applies.
  final HtmlInheritedContext? inheritedContext;

  /// Block id of the first item when [inheritedContext] carries wrapper
  /// anchors, or `null` otherwise.
  final String? anchorFirstItemId;

  /// Block id of the last item when [inheritedContext] closes a heading group,
  /// or `null` otherwise.
  final String? headingRuleLastItemId;

  @override
  bool sameLayoutAs(MarkdownRowPlanLink other) =>
      other is MarkdownListRowPlan && sameLayout(other);

  /// Whether [other] lays every item out exactly as this plan does.
  bool sameLayout(MarkdownListRowPlan other) {
    if (env != other.env ||
        markerStyle != other.markerStyle ||
        orderedWidth != other.orderedWidth ||
        markerGapBox.width != other.markerGapBox.width ||
        sharedShape != other.sharedShape ||
        itemGap != other.itemGap ||
        ordered != other.ordered ||
        tight != other.tight ||
        start != other.start ||
        delimiter != other.delimiter ||
        listDepth != other.listDepth ||
        inheritedContext != other.inheritedContext ||
        anchorFirstItemId != other.anchorFirstItemId ||
        headingRuleLastItemId != other.headingRuleLastItemId) {
      return false;
    }
    final List<double>? a = _perItemGaps;
    final List<double>? b = other._perItemGaps;
    if (a == null && b == null) {
      return true;
    }
    if (a == null || b == null || a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

/// Builds [item] of a list through [build], in the overflow box of its own
/// deep branch when it starts one.
///
/// An item starts a branch when its list is the outermost container
/// ([renderContext] has not decided on a branch above it): [build] gets the
/// branch's context, or the context of a shallow subtree when the item nests
/// too few levels to scroll. Inside a branch, or in an item that holds no
/// container, [build] gets [renderContext] itself. [key] keys the box, or,
/// handed on to [build], the item when there is no box; an item that holds
/// details blocks is built again as one opens or closes ([_DetailsBranch]),
/// and [key] keys that.
///
/// The item and not its list is the branch, so an item is laid out from
/// itself and the list's marker column alone: a virtualized list lays out
/// only the rows in view, a deep item leaves the width of the items beside
/// it as it is, and an item streamed onto a long list costs no walk of the
/// items above it.
Widget _buildListItemBranch(
  BuildContext context,
  ListItemNode item,
  MarkdownBlockRenderContext renderContext, {
  required bool ordered,
  required double orderedWidth,
  required MarkdownRenderEnvironment env,
  required Widget Function(
    BuildContext context,
    MarkdownBlockRenderContext itemContext,
    Key? itemKey,
  )
  build,
  Key? key,
}) {
  if (renderContext.nestedInsetMemo != null ||
      renderContext.nestedInsetCheckedShallow ||
      !_hasPotentialChildContainer(
        item,
        fallbackOptions: renderContext.documentOptions,
      )) {
    return build(context, renderContext, key);
  }
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownListMetrics lm = theme.listMetrics;
  Widget branchOf(
    BuildContext context,
    Key? key,
    MarkdownBlockRenderContext baseContext,
    DetailsDisclosures? disclosures,
  ) {
    final ListItemBranch? branch = listItemBranchFor(
      item,
      gutterWidth:
          (item.isTaskItem
              ? lm.effectiveCheckboxSize(theme.fontSize)
              : (ordered
                    ? orderedWidth
                    : lm.effectiveUnorderedMarkerWidth(theme.fontSize))) +
          lm.effectiveMarkerGap(theme.fontSize),
      theme: theme,
      textScaler: env.textScaler,
      fallbackOptions: baseContext.documentOptions,
      alertYields: baseContext.delegates.alertBuilder == null,
      disclosures: disclosures,
    );
    if (branch == null) {
      return build(context, baseContext.withShallowNestedSubtree(), key);
    }
    return nestedContainerOverflowBox(
      key: key,
      textDirection: env.textDirection,
      theme: theme,
      showScrollbar: baseContext.renderOptions.horizontalScrollbar,
      scrolls: branch.memo.isDeep,
      triggerWidth: branch.triggerWidth,
      expandedChildWidth: branch.expandedChildWidth,
      child: build(context, baseContext.withNestedInsetMemo(branch.memo), null),
    );
  }

  if (!_startsDetailsBranch(item, renderContext)) {
    return branchOf(context, key, renderContext, null);
  }
  return _DetailsBranch(
    key: key,
    controller: renderContext.controller,
    isStream: renderContext.streamActiveListenable != null,
    build: (BuildContext context, DetailsDisclosures disclosures) => branchOf(
      context,
      null,
      renderContext.withDetailsDisclosures(disclosures),
      disclosures,
    ),
  );
}

/// Whether [item] starts its own container or `<details>` branch when its list
/// is the outermost container.
bool _itemStartsBranch(
  ListItemNode item,
  MarkdownBlockRenderContext renderContext,
) {
  if (renderContext.nestedInsetMemo != null ||
      renderContext.nestedInsetCheckedShallow ||
      !_hasPotentialChildContainer(
        item,
        fallbackOptions: renderContext.documentOptions,
      )) {
    return false;
  }
  final _NestingFacts facts = _nestingFactsOf(
    item,
    fallbackOptions: renderContext.documentOptions,
  );
  return facts.depth >= 3 || facts.holdsDetails;
}

/// Builds item [index] of [list] with the layout facts of [plan], as
/// [_buildList] builds it inside the whole list.
///
/// [notices] are what the list draws below its last item on the row that
/// closes it, as [_buildList] draws them below the whole list: the omitted
/// items' notice at the item content inset inside the list's wrapper, then
/// the rest of an HTML conversion the list carries below that wrapper.
Widget buildMarkdownListItemRow(
  BuildContext context,
  ListNode list,
  int index,
  MarkdownBlockRenderContext renderContext,
  MarkdownListRowPlan plan, {
  List<MarkdownOmission> notices = const <MarkdownOmission>[],
}) {
  final ListItemNode item = list.items[index];
  final _ResolvedHtmlInherited resolved = _resolveHtmlInherited(
    plan.inheritedContext,
    renderContext,
  );
  final MarkdownBlockRenderContext effectiveContext =
      resolved.childRenderContext;
  Widget built = _buildListItemBranch(
    context,
    item,
    effectiveContext,
    ordered: plan.ordered,
    orderedWidth: plan.orderedWidth,
    env: plan.env,
    build:
        (
          BuildContext context,
          MarkdownBlockRenderContext itemContext,
          Key? itemKey,
        ) => _buildListItem(
          context,
          item,
          itemContext,
          ordered: plan.ordered,
          index: index,
          start: plan.start,
          delimiter: plan.delimiter,
          tight: list.isItemTight(index),
          childContextOverride: itemContext.copyWith(
            listDepth: itemContext.listDepth + 1,
          ),
          envOverride: plan.env,
          markerStyleOverride: plan.markerStyle,
          orderedMarkerWidth: plan.orderedWidth,
          markerGapBoxOverride: plan.markerGapBox,
          sharedShape: plan.sharedShape,
          key: itemKey,
        ),
  );
  // The item's own scope holds the item alone, as inside the whole list;
  // the list's notices and wrapper sit around it.
  built = _wrapNestedBlockScope(effectiveContext, item, built);
  final List<Widget> rest = <Widget>[];
  if (notices.isNotEmpty) {
    final List<Widget> items = <Widget>[];
    for (final MarkdownOmission notice in notices) {
      if (notice.kind == MarkdownOmissionKind.htmlListItems) {
        items.add(
          _listItemsNotice(
            context,
            list,
            effectiveContext,
            env: plan.env,
            markerStyle: plan.markerStyle,
            orderedWidth: plan.orderedWidth,
            markerGap: plan.markerGapBox.width,
          ),
        );
      } else {
        rest.add(buildOmissionNotice(context, notice, renderContext));
      }
    }
    if (items.isNotEmpty) {
      built = FirstChildBaselineColumn(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        mayReceiveFloats: effectiveContext.mayReceiveFloats,
        children: <Widget>[built, ...items],
      );
    }
  }
  if (plan.inheritedContext != null || resolved.effectiveWrapperStyle != null) {
    built = _wrapHtmlInheritedBlock(
      node: list,
      renderContext: effectiveContext,
      inherited: plan.inheritedContext,
      effectiveWrapperStyle: resolved.effectiveWrapperStyle,
      linkDestination: resolved.linkDestination,
      linkTitle: resolved.linkTitle,
      linkOnTap: resolved.linkOnTap,
      newAnchorSlugs: index == 0 ? resolved.newAnchorSlugs : const <String>[],
      emitHeadingRule: index == list.items.length - 1,
      built: built,
    );
  }
  if (rest.isEmpty) {
    return built;
  }
  return FirstChildBaselineColumn(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    mayReceiveFloats: effectiveContext.mayReceiveFloats,
    children: <Widget>[built, ...rest],
  );
}

/// Builds one sliver row of a top-level block split into rows, avoiding
/// stateful wrapper overhead when [MarkdownBlockRenderContext.blockController]
/// is `null`.
Widget buildContainerItemWidget({
  required Key key,
  required MarkdownBlockNode topBlock,
  required MarkdownBlockNode rowBlock,
  required int itemIndex,
  required MarkdownBlockRenderContext renderContext,
  required double bottomSpacing,
  required Widget prebuiltInner,
  BlockSpanHandle? spanHandle,
}) {
  if (renderContext.blockController != null) {
    return MarkdownContainerItemWidget(
      key: key,
      topBlock: topBlock,
      rowBlock: rowBlock,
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

/// Sliver row of a top-level block split into rows (an item of a
/// virtualized list, or a row of a split container at any depth),
/// registering the top block's [MarkdownBlockNode.blockId] and the row's own
/// position with [MarkdownController] while mounted.
final class MarkdownContainerItemWidget extends StatefulWidget {
  /// Creates a [MarkdownContainerItemWidget].
  const MarkdownContainerItemWidget({
    super.key,
    required this.topBlock,
    required this.rowBlock,
    required this.itemIndex,
    required this.renderContext,
    required this.bottomSpacing,
    required this.prebuiltInner,
    this.spanHandle,
  });

  /// Top-level block the row belongs to.
  final MarkdownBlockNode topBlock;

  /// First block this row renders: a list item, or a child of a split
  /// container.
  final MarkdownBlockNode rowBlock;

  /// Zero-based position of the row among [topBlock]'s rows.
  final int itemIndex;

  /// Shared rendering context.
  final MarkdownBlockRenderContext renderContext;

  /// Spacing applied after this row.
  final double bottomSpacing;

  /// Pre-built row widget reused across spacing edits.
  final Widget prebuiltInner;

  /// Optional handle backing the top block's [MarkdownBlockScope].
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
        oldWidget.topBlock.blockId != widget.topBlock.blockId ||
        oldWidget.rowBlock.blockId != widget.rowBlock.blockId ||
        oldWidget.itemIndex != widget.itemIndex) {
      _unregister(oldWidget.renderContext.blockController, oldWidget);
      _register(widget.renderContext.blockController, widget);
    } else if (widget.renderContext.blockController != null &&
        findDrawingOf(oldWidget.renderContext.delegates) !=
            findDrawingOf(widget.renderContext.delegates)) {
      recordFindDrawing(
        widget.renderContext.blockController!,
        findDrawingOf(widget.renderContext.delegates),
      );
    }
    final MarkdownController? controller = widget.renderContext.blockController;
    if (controller != null &&
        oldWidget.renderContext.theme != widget.renderContext.theme) {
      markdownBlockAppearanceChanged(controller, widget.topBlock.blockId);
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
    recordFindDrawing(controller, findDrawingOf(w.renderContext.delegates));
    controller.registerBlock(w.topBlock.blockId, context);
    registerControllerContainerItem(
      controller,
      w.topBlock.blockId,
      w.rowBlock.blockId,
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
    controller.unregisterBlock(w.topBlock.blockId, context);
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
    EdgeInsetsDirectional.fromSTEB(18.0, 10.0, 12.0, 10.0);
const EdgeInsetsDirectional _defaultBlockQuoteContainerPaddingNoTop =
    EdgeInsetsDirectional.fromSTEB(18.0, 0.0, 12.0, 10.0);
const EdgeInsetsDirectional _defaultBlockQuoteContainerPaddingNoBottom =
    EdgeInsetsDirectional.fromSTEB(18.0, 10.0, 12.0, 0.0);
const EdgeInsetsDirectional _defaultBlockQuoteContainerPaddingNoVertical =
    EdgeInsetsDirectional.fromSTEB(18.0, 0.0, 12.0, 0.0);
const EdgeInsetsDirectional _defaultAlertPadding =
    EdgeInsetsDirectional.fromSTEB(18.0, 10.0, 14.0, 12.0);
const BorderRadiusDirectional _defaultAlertBorderRadius =
    BorderRadiusDirectional.only(
      topEnd: Radius.circular(8.0),
      bottomEnd: Radius.circular(8.0),
    );
const EdgeInsets _defaultTableCellPadding = EdgeInsets.symmetric(
  horizontal: 12.0,
  vertical: 8.0,
);
const BoxConstraints _defaultTableRichCellConstraints = BoxConstraints(
  minWidth: 24.0,
);
const EdgeInsetsDirectional _defaultDefinitionIndent =
    EdgeInsetsDirectional.only(start: 16.0, top: 4.0);
const EdgeInsetsDirectional _defaultDefinitionContentPadding =
    EdgeInsetsDirectional.only(start: 12.0);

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
/// One slot holds one row, so memory is bounded by the largest row edited
/// last. A host with many rows leaves a row's first build out of its slot; a
/// host of one streamed block passes every build through its own.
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

/// Returns the stable widget and state identity of [node] inside a container
/// or branch: its runtime type and source start offset in a stream when [node]
/// carries a parsed span, so tail-group [MarkdownBlockNode.blockId] prefix
/// changes leave mounted elements, focus and uncontrolled `<details>` open
/// state in place, and [MarkdownBlockNode.blockId] otherwise.
String _nestedBlockViewId(
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  if (renderContext.streamActiveListenable != null &&
      node.span != SourceSpan.zero) {
    return '${node.runtimeType}@${node.span.startOffset}';
  }
  return node.blockId;
}

/// The gate for a block built inside another block while its row is
/// rebuilt: the widget [node] was built into at the row's last rebuild when
/// [reusableBuiltBlock] holds, else [build]'s result; outside a rebuild,
/// [build]'s result.
Widget _buildNestedBlock(
  MarkdownBlockRenderContext renderContext,
  MarkdownBlockNode node,
  Object? facts,
  Widget Function() build, {
  String? reuseId,
}) {
  final _NestedBuildScope? scope = _activeNestedScope;
  if (scope == null) {
    return build();
  }
  final String key = reuseId ?? _nestedBlockViewId(node, renderContext);
  final _NestedBuilt? previous = scope.previous?[key];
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
  scope.built[key] = _NestedBuilt(node, renderContext, facts, widget);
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

/// Package-internal wrapper giving the blocks distributed from one HTML `<a>`
/// element a single pointer tap target, click cursor, link semantics node
/// holding the blocks' nodes, and, through one [MarkdownLinkFocus], one Tab
/// stop: Enter and Space follow the link, focus reveals the target, and a
/// ring is drawn around the target's box while it holds focus.
///
/// With no tap action it is its [child] alone, with no focus node.
final class MarkdownBlockLinkTarget extends StatefulWidget {
  /// Creates a [MarkdownBlockLinkTarget].
  const MarkdownBlockLinkTarget({
    super.key,
    required this.destination,
    this.title,
    required this.onTap,
    required this.theme,
    required this.child,
  });

  /// Normalized destination URL of the enclosing HTML `<a>` wrapper.
  final String destination;

  /// Optional `title` attribute of the enclosing HTML `<a>` wrapper.
  final String? title;

  /// Tap action activating the link, or `null` when the link is inactive.
  final VoidCallback? onTap;

  /// Theme supplying the focus ring's colour and chrome metrics.
  final MarkdownThemeData theme;

  /// Rendered block subtree inside the link target.
  final Widget child;

  @override
  State<MarkdownBlockLinkTarget> createState() =>
      _MarkdownBlockLinkTargetState();
}

final class _MarkdownBlockLinkTargetState
    extends State<MarkdownBlockLinkTarget> {
  MarkdownLinkFocus? _focus;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _syncFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _focus?.reparent();
  }

  @override
  void didUpdateWidget(covariant MarkdownBlockLinkTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFocus();
  }

  @override
  void dispose() {
    _focus?.dispose();
    _focus = null;
    super.dispose();
  }

  void _syncFocus() {
    if (widget.onTap == null) {
      _focus?.dispose();
      _focus = null;
      _focused = false;
      return;
    }
    _focus ??= MarkdownLinkFocus(
      context: context,
      rect: _traversalRect,
      activation: () => widget.onTap,
      onFocusChange: _handleFocusChange,
      debugLabel: 'Markdown block link',
    );
  }

  RenderBox? get _box {
    final RenderObject? object = mounted ? context.findRenderObject() : null;
    return object is RenderBox && object.attached ? object : null;
  }

  /// The target's box in global coordinates.
  Rect _traversalRect() {
    final RenderBox? box = _box;
    if (box == null || !box.hasSize) {
      return Rect.zero;
    }
    return Rect.fromPoints(
      box.localToGlobal(Offset.zero),
      box.localToGlobal(box.size.bottomRight(Offset.zero)),
    );
  }

  void _handleFocusChange() {
    final bool focused = _focus?.hasPrimaryFocus ?? false;
    if (focused != _focused) {
      setState(() {
        _focused = focused;
      });
    }
    if (focused) {
      _focus?.revealWhenLaidOut(() => _box, (RenderBox box) {
        final Rect bounds = Offset.zero & box.size;
        return MarkdownLinkFocus.revealRectOf(
          box,
          bounds: bounds,
          first: _firstLineRect(box) ?? bounds,
        );
      });
    }
  }

  /// The first line of text drawn inside [box], across the box's width, in
  /// [box]'s coordinates, or `null` when it draws no text.
  static Rect? _firstLineRect(RenderBox box) {
    RenderBox? text;
    void visit(RenderObject object) {
      if (text != null) {
        return;
      }
      if (object is RenderBox &&
          object.hasSize &&
          markdownTextLayoutOf(object) != null) {
        text = object;
        return;
      }
      object.visitChildren(visit);
    }

    box.visitChildren(visit);
    final RenderBox? found = text;
    if (found == null) {
      return null;
    }
    final MarkdownTextLayout layout = markdownTextLayoutOf(found)!;
    if (layout.lineMetrics.isEmpty) {
      return null;
    }
    final line = layout.lineMetrics.first;
    final double top =
        box.globalToLocal(found.localToGlobal(Offset.zero)).dy +
        line.baseline -
        line.ascent;
    return Rect.fromLTWH(0.0, top, box.size.width, line.height);
  }

  @override
  Widget build(BuildContext context) {
    final VoidCallback? tapAction = widget.onTap;
    final MarkdownLinkFocus? focus = _focus;
    if (tapAction == null || focus == null) {
      return widget.child;
    }
    focus.reparent();
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    return focus.semantics(
      url: Uri.tryParse(widget.destination),
      onTap: tapAction,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: tapAction,
          excludeFromSemantics: true,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: _focused
                ? MarkdownLinkFocus.ringDecoration(
                    color: theme.accent,
                    width: chrome.focusBorderWidth,
                    radius: chrome.focusBorderRadius,
                  )
                : const BoxDecoration(),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

TextStyle? _htmlWrapperTextStyle(List<HtmlWrapperEntry> wrappers) {
  FontWeight? fontWeight;
  FontStyle? fontStyle;
  bool underline = false;
  bool lineThrough = false;
  for (int i = 0; i < wrappers.length; i++) {
    switch (wrappers[i].kind) {
      case HtmlWrapperKind.bold:
        fontWeight = FontWeight.bold;
      case HtmlWrapperKind.italic:
        fontStyle = FontStyle.italic;
      case HtmlWrapperKind.underline:
        underline = true;
      case HtmlWrapperKind.strikethrough:
        lineThrough = true;
      case HtmlWrapperKind.link:
      case HtmlWrapperKind.span:
      case HtmlWrapperKind.kbd:
      case HtmlWrapperKind.font:
      case HtmlWrapperKind.other:
        break;
    }
  }
  final TextDecoration? decoration = underline && lineThrough
      ? TextDecoration.combine(const <TextDecoration>[
          TextDecoration.underline,
          TextDecoration.lineThrough,
        ])
      : underline
      ? TextDecoration.underline
      : lineThrough
      ? TextDecoration.lineThrough
      : null;
  if (fontWeight == null && fontStyle == null && decoration == null) {
    return null;
  }
  return TextStyle(
    fontWeight: fontWeight,
    fontStyle: fontStyle,
    decoration: decoration,
  );
}

TextStyle? _mergeWrapperStyles(TextStyle? outer, TextStyle? inner) {
  if (outer == null) {
    return inner;
  }
  if (inner == null) {
    return outer;
  }
  final TextDecoration? outerDec = outer.decoration;
  final TextDecoration? innerDec = inner.decoration;
  final TextDecoration? combinedDec;
  if (outerDec == null) {
    combinedDec = innerDec;
  } else if (innerDec == null || outerDec == innerDec) {
    combinedDec = outerDec;
  } else {
    combinedDec = TextDecoration.combine(<TextDecoration>[outerDec, innerDec]);
  }
  return TextStyle(
    fontWeight: inner.fontWeight ?? outer.fontWeight,
    fontStyle: inner.fontStyle ?? outer.fontStyle,
    decoration: combinedDec,
  );
}

bool _hasWrapperAnchor(List<HtmlWrapperEntry> wrappers) {
  for (int i = 0; i < wrappers.length; i++) {
    final HtmlWrapperEntry entry = wrappers[i];
    if ((entry.anchorId != null && entry.anchorId!.isNotEmpty) ||
        (entry.anchorName != null && entry.anchorName!.isNotEmpty)) {
      return true;
    }
  }
  return false;
}

List<Widget> _headingRuleWidgets(
  FastTextChrome chrome,
  Color ruleColor,
) => <Widget>[
  chrome.dividerSpacing == 6.0
      ? const SizedBox(height: 6.0)
      : SizedBox(height: chrome.dividerSpacing),
  MarkdownFlowRule(
    child: ColoredBox(
      color: ruleColor,
      child: chrome.dividerThickness == 1.0
          ? const SizedBox(width: double.infinity, height: 1.0)
          : SizedBox(width: double.infinity, height: chrome.dividerThickness),
    ),
  ),
];

typedef _ResolvedHtmlInherited = ({
  MarkdownBlockRenderContext childRenderContext,
  TextStyle? effectiveWrapperStyle,
  String? linkDestination,
  String? linkTitle,
  VoidCallback? linkOnTap,
  List<String> newAnchorSlugs,
});

/// A live link of an HTML wrapper chain: its entry and its resolution.
typedef _BlockLink = ({
  HtmlWrapperEntry entry,
  String destination,
  VoidCallback? onTap,
});

/// Whether [entry] is one a block link target may open from: a link entry.
bool _isBlockLinkEntry(HtmlWrapperEntry entry) =>
    entry.kind == HtmlWrapperKind.link;

/// Whether [block]'s inherited wrappers hold a link entry, so under some
/// render context it opens a block link target around itself.
bool blockMayOpenBlockLink(MarkdownBlockNode block) {
  final HtmlInheritedContext? inherited = htmlInheritedContextOf(block);
  if (inherited == null) {
    return false;
  }
  for (final HtmlWrapperEntry entry in inherited.wrappers) {
    if (_isBlockLinkEntry(entry)) {
      return true;
    }
  }
  return false;
}

/// Whether the consecutive blocks [a] and [b] may open the identical live
/// link entry under some render context, so [_blockLinkRuns] may draw them
/// inside one block link target: their inherited wrappers share a link
/// entry.
///
/// This is the one rule of which blocks may form one link run: a column's
/// [_blockLinkRuns] extends a run only across a pair it holds for, and the
/// row table keeps every such run in one row, inside a container and among
/// the top-level blocks alike, so no run a column draws crosses a row.
bool blocksMayShareBlockLink(MarkdownBlockNode a, MarkdownBlockNode b) {
  final HtmlInheritedContext? first = htmlInheritedContextOf(a);
  if (first == null) {
    return false;
  }
  final HtmlInheritedContext? second = htmlInheritedContextOf(b);
  if (second == null) {
    return false;
  }
  for (final HtmlWrapperEntry x in first.wrappers) {
    if (!_isBlockLinkEntry(x)) {
      continue;
    }
    for (final HtmlWrapperEntry y in second.wrappers) {
      if (identical(x, y)) {
        return true;
      }
    }
  }
  return false;
}

/// The link a block whose inherited [wrappers] are these opens: the
/// innermost link entry that resolves under [renderContext], when it is not
/// the link already around the block ([MarkdownBlockRenderContext
/// .enclosingBlockLink]); `null` otherwise.
_BlockLink? _newBlockLinkOf(
  List<HtmlWrapperEntry> wrappers,
  MarkdownBlockRenderContext renderContext,
) {
  for (int i = wrappers.length - 1; i >= 0; i--) {
    final HtmlWrapperEntry entry = wrappers[i];
    if (!_isBlockLinkEntry(entry)) {
      continue;
    }
    final ({String destination, VoidCallback? onTap})? resolved =
        resolveMarkdownLink(
          destination: entry.destination,
          title: entry.title,
          isBlocked: entry.isBlocked,
          delegates: renderContext.delegates,
          urlPolicy: renderContext.urlPolicy,
          controller: renderContext.controller,
        );
    if (resolved != null) {
      return entry == renderContext.enclosingBlockLink
          ? null
          : (
              entry: entry,
              destination: resolved.destination,
              onTap: resolved.onTap,
            );
    }
  }
  return null;
}

/// The link [block] opens under [renderContext] when it has an action, so a
/// block link target is drawn for it; `null` otherwise.
_BlockLink? _activeBlockLinkOf(
  MarkdownBlockNode block,
  MarkdownBlockRenderContext renderContext,
) {
  final HtmlInheritedContext? inherited = htmlInheritedContextOf(block);
  if (inherited == null || inherited.wrappers.isEmpty) {
    return null;
  }
  final _BlockLink? link = _newBlockLinkOf(inherited.wrappers, renderContext);
  return link != null && link.onTap != null ? link : null;
}

_ResolvedHtmlInherited _resolveHtmlInherited(
  HtmlInheritedContext? inherited,
  MarkdownBlockRenderContext renderContext,
) {
  final bool hasInherited = inherited != null && !inherited.isEmpty;
  MarkdownBlockRenderContext childRenderContext = renderContext;
  TextStyle? effectiveWrapperStyle = renderContext.inheritedWrapperStyle;
  String? linkDestination;
  String? linkTitle;
  VoidCallback? linkOnTap;
  List<String> newAnchorSlugs = const <String>[];

  if (hasInherited) {
    final List<HtmlWrapperEntry> wrappers = inherited.wrappers;
    if (wrappers.isNotEmpty) {
      effectiveWrapperStyle = _mergeWrapperStyles(
        renderContext.inheritedWrapperStyle,
        _htmlWrapperTextStyle(wrappers),
      );
      final _BlockLink? newLink = _newBlockLinkOf(wrappers, renderContext);
      if (newLink != null) {
        linkDestination = newLink.destination;
        linkTitle = newLink.entry.title;
        linkOnTap = newLink.onTap;
      }
      List<String>? mountedAnchors = renderContext.mountedWrapperAnchors;
      if (renderContext.controller != null) {
        List<String>? collected;
        for (int i = 0; i < wrappers.length; i++) {
          final HtmlWrapperEntry entry = wrappers[i];
          final String? id = entry.anchorId;
          if (id != null &&
              id.isNotEmpty &&
              (mountedAnchors == null || !mountedAnchors.contains(id)) &&
              (collected == null || !collected.contains(id))) {
            (collected ??= <String>[]).add(id);
          }
          final String? name = entry.anchorName;
          if (name != null &&
              name.isNotEmpty &&
              name != id &&
              (mountedAnchors == null || !mountedAnchors.contains(name)) &&
              (collected == null || !collected.contains(name))) {
            (collected ??= <String>[]).add(name);
          }
        }
        if (collected != null && collected.isNotEmpty) {
          newAnchorSlugs = collected;
          mountedAnchors = mountedAnchors == null
              ? collected
              : <String>[...mountedAnchors, ...collected];
        }
      }
      childRenderContext = renderContext.withHtmlInherited(
        enclosingBlockLink: newLink?.entry ?? renderContext.enclosingBlockLink,
        inheritedHeadingLevel:
            inherited.headingLevel ?? renderContext.inheritedHeadingLevel,
        inheritedWrapperStyle: effectiveWrapperStyle,
        mountedWrapperAnchors: mountedAnchors,
      );
    } else {
      childRenderContext = renderContext.withHtmlInherited(
        enclosingBlockLink: renderContext.enclosingBlockLink,
        inheritedHeadingLevel:
            inherited.headingLevel ?? renderContext.inheritedHeadingLevel,
        inheritedWrapperStyle: effectiveWrapperStyle,
        mountedWrapperAnchors: renderContext.mountedWrapperAnchors,
      );
    }
  }

  return (
    childRenderContext: childRenderContext,
    effectiveWrapperStyle: effectiveWrapperStyle,
    linkDestination: linkDestination,
    linkTitle: linkTitle,
    linkOnTap: linkOnTap,
    newAnchorSlugs: newAnchorSlugs,
  );
}

/// Whether [block] draws anything, so that the HTML `<a>` around it takes a
/// target: a block link around a block that draws nothing (an empty
/// paragraph, say) has no target, no focus node and no Tab stop, as a text
/// link that draws nothing has none.
bool _drawsInsideBlockLink(
  MarkdownBlockNode block,
  MarkdownBlockRenderContext renderContext,
) =>
    !canBeVisuallyEmptyBlock(block, false) ||
    !isVisuallyEmptyBlock(
      block,
      showFrontmatter: false,
      fallbackOptions: renderContext.documentOptions,
    );

Widget _wrapHtmlInheritedBlock({
  required MarkdownBlockNode node,
  required MarkdownBlockRenderContext renderContext,
  required HtmlInheritedContext? inherited,
  required TextStyle? effectiveWrapperStyle,
  required String? linkDestination,
  required String? linkTitle,
  required VoidCallback? linkOnTap,
  required List<String> newAnchorSlugs,
  required Widget built,
  bool emitHeadingRule = true,
}) {
  Widget result = built;
  final MarkdownBuilderDelegates delegates = renderContext.delegates;
  final bool isBuiltInMermaid =
      node is CodeBlockNode &&
      delegates.diagramBuilder == null &&
      delegates.enableBuiltInMermaid &&
      isMermaidFence(node, options: renderContext.documentOptions);
  final bool hasHostBuilder =
      (node is CodeBlockNode &&
          !isBuiltInMermaid &&
          (delegates.codeBlockBuilder != null ||
              delegates.diagramBuilder != null)) ||
      (node is MathBlockNode && delegates.mathBlockBuilder != null);
  if (effectiveWrapperStyle != null && hasHostBuilder) {
    if (node is CodeBlockNode && delegates.diagramBuilder != null) {
      result = Builder(
        builder: (BuildContext outerContext) {
          final DefaultTextStyle ambient = DefaultTextStyle.of(outerContext);
          return DefaultTextStyle.merge(
            style: effectiveWrapperStyle,
            child: _ConsumerCodeBlockHost(
              node: node,
              renderContext: renderContext,
              ambientDefaultTextStyle: ambient,
            ),
          );
        },
      );
    } else {
      result = DefaultTextStyle.merge(
        style: effectiveWrapperStyle,
        child: result,
      );
    }
  }
  if (linkOnTap != null &&
      linkDestination != null &&
      _drawsInsideBlockLink(node, renderContext)) {
    result = MarkdownBlockLinkTarget(
      destination: linkDestination,
      title: linkTitle,
      onTap: linkOnTap,
      theme: renderContext.theme,
      child: result,
    );
  }
  if (newAnchorSlugs.isNotEmpty && renderContext.controller != null) {
    result = MarkdownAnchorTarget(
      slugs: newAnchorSlugs,
      controller: renderContext.controller,
      child: result,
    );
  }
  if (emitHeadingRule &&
      inherited != null &&
      inherited.endsHeadingGroup &&
      inherited.headingLevel != null) {
    final MarkdownThemeData theme = renderContext.theme;
    final FastTextChrome groupChrome = headingChromeOf(
      inherited.headingLevel!,
      theme.blockMetrics,
      theme,
    );
    final Color? ruleColor = groupChrome.dividerColor;
    if (ruleColor != null) {
      result = FirstChildBaselineColumn(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        mayReceiveFloats: renderContext.mayReceiveFloats,
        children: <Widget>[
          result,
          ..._headingRuleWidgets(groupChrome, ruleColor),
        ],
      );
    }
  }
  return result;
}

/// Builds a native Flutter widget for any [MarkdownBlockNode].
///
/// With [slice], [node] is a block split into sliver rows and only the part
/// of one row is built: its slice of children inside [node]'s column and
/// wrappers, [node]'s anchors on its first row and what [node] draws below
/// its children on its last, its notices ([MarkdownRowSlice.notices])
/// included.
Widget buildMarkdownBlockWidget(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  bool isTopLevel = false,
  bool? emitTopLevelSemantics,
  bool suppressHeadingDivider = false,
  bool suppressHeadingTopPadding = false,
  MarkdownRowSlice? slice,
}) {
  if (slice != null && node is ListNode) {
    return buildMarkdownListItemRow(
      context,
      node,
      slice.start,
      renderContext,
      slice.listPlan!,
      notices: slice.notices,
    );
  }
  final HtmlInheritedContext? inherited = htmlInheritedContextOf(node);
  final bool hasInherited = inherited != null && !inherited.isEmpty;
  final _ResolvedHtmlInherited resolved = _resolveHtmlInherited(
    inherited,
    renderContext,
  );
  final MarkdownBlockRenderContext childRenderContext =
      resolved.childRenderContext;
  final TextStyle? effectiveWrapperStyle = resolved.effectiveWrapperStyle;
  final String? linkDestination = resolved.linkDestination;
  final String? linkTitle = resolved.linkTitle;
  final VoidCallback? linkOnTap = resolved.linkOnTap;
  final List<String> newAnchorSlugs = resolved.newAnchorSlugs;

  final MarkdownThemeData theme = childRenderContext.theme;

  final Widget built;
  switch (node) {
    case FrontmatterNode():
      final MarkdownFrontmatterBuilder? frontmatterBuilder =
          childRenderContext.delegates.frontmatterBuilder;
      final Widget card = frontmatterBuilder != null
          ? frontmatterBuilder(context, node)
          : _buildFrontmatterCard(node, theme);
      final int omittedEntries = node.omittedEntryCount;
      built = omittedEntries <= 0
          ? card
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                card,
                buildOmissionNotice(
                  context,
                  MarkdownOmission(
                    kind: MarkdownOmissionKind.frontmatterEntries,
                    count: omittedEntries,
                  ),
                  childRenderContext,
                ),
              ],
            );
    case HeadingNode():
      built = _buildHeading(
        context,
        node,
        childRenderContext,
        isTopLevel: isTopLevel,
        emitTopLevelSemantics: emitTopLevelSemantics,
        suppressDivider: suppressHeadingDivider,
        suppressTopPadding: suppressHeadingTopPadding,
      );
    case ParagraphNode():
      built = _buildParagraph(context, node, childRenderContext);
    case CodeBlockNode():
      built = _buildCodeBlock(context, node, childRenderContext);
    case BlockQuoteNode():
      built = _buildContainerBranch(
        context,
        node,
        childRenderContext,
        (BuildContext context, MarkdownBlockRenderContext branchContext) =>
            _buildBlockQuote(context, node, branchContext),
      );
    case AlertNode():
      built = _buildContainerBranch(
        context,
        node,
        childRenderContext,
        (BuildContext context, MarkdownBlockRenderContext branchContext) =>
            _buildAlert(context, node, branchContext),
      );
    case ListNode():
      built = _buildList(context, node, childRenderContext);
    case ListItemNode():
      built = _buildListItem(
        context,
        node,
        childRenderContext,
        ordered: false,
        index: 0,
        start: 1,
        delimiter: '-',
        tight: node.tight ?? false,
      );
    case TableNode():
      built = _buildTable(context, node, childRenderContext);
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
        childRenderContext,
        emitTopLevelSemantics: isTopLevel,
        slice: slice,
      );
    case DetailsBlockNode():
      final Key detailsKey = ValueKey<String>(
        'details-${_nestedBlockViewId(node, childRenderContext)}',
      );
      built = _buildContainerBranch(
        context,
        node,
        childRenderContext,
        key: detailsKey,
        (BuildContext context, MarkdownBlockRenderContext branchContext) =>
            _MarkdownDetailsBlock(
              key: detailsKey,
              node: node,
              renderContext: branchContext,
            ),
      );
    case AlignedBlockNode():
      built = _buildAlignedBlock(
        context,
        node,
        childRenderContext,
        slice: slice,
      );
    case FigureBlockNode():
      built = _buildContainerBranch(
        context,
        node,
        childRenderContext,
        (BuildContext context, MarkdownBlockRenderContext branchContext) =>
            _buildFigureBlock(context, node, branchContext),
      );
    case MathBlockNode():
      built = _buildMathBlock(context, node, childRenderContext);
    case DefinitionListNode():
      built = _buildContainerBranch(
        context,
        node,
        childRenderContext,
        (BuildContext context, MarkdownBlockRenderContext branchContext) =>
            _buildDefinitionList(context, node, branchContext),
      );
    case FootnoteDefinitionNode():
      built = _buildContainerBranch(
        context,
        node,
        childRenderContext,
        (BuildContext context, MarkdownBlockRenderContext branchContext) =>
            _buildFootnoteDefinition(context, node, branchContext),
      );
    case FootnoteSectionNode():
      built = _buildFootnoteSection(context, node, childRenderContext);
  }
  final Widget wrapped = (hasInherited || effectiveWrapperStyle != null)
      ? _wrapHtmlInheritedBlock(
          node: node,
          renderContext: childRenderContext,
          inherited: inherited,
          effectiveWrapperStyle: effectiveWrapperStyle,
          linkDestination: linkDestination,
          linkTitle: linkTitle,
          linkOnTap: linkOnTap,
          newAnchorSlugs: slice == null || slice.opens
              ? newAnchorSlugs
              : const <String>[],
          emitHeadingRule: slice == null || slice.closes,
          built: built,
        )
      : built;
  // What [node] draws below its content: the rest of an HTML conversion it
  // carries, or, on a row of a split block, the notices of the row that
  // closes it. An HTML block draws its own, after its fragment.
  final List<MarkdownOmission> below = node is HtmlBlockNode
      ? const <MarkdownOmission>[]
      : slice != null
      ? slice.notices
      : inherited?.restOmitted == true
      ? htmlBlockRestOmissions
      : const <MarkdownOmission>[];
  final Widget drawn = below.isEmpty
      ? wrapped
      : FirstChildBaselineColumn(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          mayReceiveFloats: renderContext.mayReceiveFloats,
          children: <Widget>[
            wrapped,
            for (int i = 0; i < below.length; i++)
              buildOmissionNotice(
                context,
                below[i],
                renderContext,
                spaceAbove:
                    i > 0 ||
                    !_drawsNothingAboveRest(
                      node,
                      renderContext.documentOptions,
                    ),
              ),
          ],
        );
  // A split block's own anchor and span scope stay off its rows: each row
  // holds its own blocks' scopes, and the top block's comes from the row.
  if (isTopLevel || slice != null) {
    return drawn;
  }
  return _wrapNestedBlockScope(renderContext, node, drawn);
}

/// Whether [node]'s own builder draws nothing, so the notice of the HTML
/// conversion's rest that [node] carries takes no space above it.
///
/// Read only for a node that carries that rest, apart from which it answers
/// as [isVisuallyEmptyBlock] does.
bool _drawsNothingAboveRest(MarkdownBlockNode node, MarkdownOptions? options) =>
    _canBeEmptyChild(node) &&
    _drawsNothing(
      node,
      showFrontmatter: false,
      fallbackOptions: options,
      restDraws: false,
    );

/// Count of single-pass nested container inset pre-passes executed in debug
/// builds.
@visibleForTesting
int debugNestedInsetPrePassCount = 0;

/// Count of recursive deep-nesting structural walks executed in debug builds.
@visibleForTesting
int debugDeepNestingCheckCount = 0;

/// Count of the blocks the deep-nesting structural walks have read in debug
/// builds.
@visibleForTesting
int debugDeepNestingVisitCount = 0;

bool _countDeepNestingVisit() {
  debugDeepNestingVisitCount++;
  return true;
}

/// Count of [isVisuallyEmptyBlock] evaluations executed in debug builds; an
/// answer kept for the block's content and options is not an evaluation.
@visibleForTesting
int debugVisuallyEmptyCheckCount = 0;

/// Count of [canBeVisuallyEmptyBlock] gate checks executed in debug builds.
@visibleForTesting
int debugVisibleBlocksGateCount = 0;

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

bool _canBeEmptyChild(MarkdownBlockNode block) => switch (block) {
  FrontmatterNode() => true,
  HtmlBlockNode() => true,
  ParagraphNode() => !firstStepDraws(block.children),
  AlignedBlockNode() =>
    block.children.isEmpty || _canBeEmptyChild(block.children.first),
  TableNode() => block.headers.isEmpty && block.rows.isEmpty,
  HeadingNode() ||
  BlockQuoteNode() ||
  AlertNode() ||
  ListNode() ||
  ListItemNode() ||
  DetailsBlockNode() ||
  FigureBlockNode() ||
  CodeBlockNode() ||
  ThematicBreakNode() ||
  MathBlockNode() ||
  DefinitionListNode() ||
  FootnoteDefinitionNode() ||
  FootnoteSectionNode() => false,
};

/// Constant-time gate returning whether [block] could take no visible room
/// under [showFrontmatter].
///
/// Returning `false` guarantees [block] draws visible content; returning `true`
/// means [isVisuallyEmptyBlock] must inspect [block] to decide.
bool canBeVisuallyEmptyBlock(MarkdownBlockNode block, bool showFrontmatter) {
  assert(() {
    debugVisibleBlocksGateCount++;
    return true;
  }());
  return switch (block) {
    FrontmatterNode() => !showFrontmatter,
    HtmlBlockNode() => true,
    ParagraphNode() => !firstStepDraws(block.children),
    AlignedBlockNode() =>
      block.children.isEmpty || _canBeEmptyChild(block.children.first),
    TableNode() => block.headers.isEmpty && block.rows.isEmpty,
    HeadingNode() ||
    BlockQuoteNode() ||
    AlertNode() ||
    ListNode() ||
    ListItemNode() ||
    DetailsBlockNode() ||
    FigureBlockNode() ||
    CodeBlockNode() ||
    ThematicBreakNode() ||
    MathBlockNode() ||
    DefinitionListNode() ||
    FootnoteDefinitionNode() ||
    FootnoteSectionNode() => false,
  };
}

/// Returns whether [block] renders no visible content (a hidden
/// [FrontmatterNode], a [ParagraphNode] whose inlines draw no line and host no
/// float, an [AlignedBlockNode] whose children are all visually empty, or an
/// [HtmlBlockNode] whose resolved fragment draws no content).
///
/// A block that reports an omission is never empty, since its notice takes
/// room: an [HtmlBlockNode] reads it from the fragment the check resolves
/// anyway, and any other kind from its [MarkdownBlockNode.omissions], which
/// for a paragraph or an aligned block is the rest of an HTML conversion.
///
/// The answer is a fact of the block's content under [fallbackOptions], so it
/// is kept per [MarkdownBlockNode.contentIdentity] and options: a block shown
/// again, by another host or after an edit that left it unchanged, is not
/// read again.
bool isVisuallyEmptyBlock(
  MarkdownBlockNode block, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  if (block is FrontmatterNode) {
    assert(() {
      debugVisuallyEmptyCheckCount++;
      return true;
    }());
    return !showFrontmatter;
  }
  final Object key = block.contentIdentity;
  ({MarkdownOptions? options, bool empty})? cached;
  try {
    cached = _visuallyEmptyExpando[key];
  } on ArgumentError {
    cached = null;
  }
  if (cached != null && cached.options == fallbackOptions) {
    return cached.empty;
  }
  assert(() {
    debugVisuallyEmptyCheckCount++;
    return true;
  }());
  final bool empty = _drawsNothing(
    block,
    showFrontmatter: showFrontmatter,
    fallbackOptions: fallbackOptions,
  );
  try {
    _visuallyEmptyExpando[key] = (options: fallbackOptions, empty: empty);
  } on ArgumentError {
    // Compile-time const nodes cannot host Expando values on all runtimes.
  }
  return empty;
}

final Expando<({MarkdownOptions? options, bool empty})> _visuallyEmptyExpando =
    Expando<({MarkdownOptions? options, bool empty})>();

/// Whether [block] draws no line and holds a floated image: a paragraph
/// whose only drawn content is floats, or an HTML or aligned block whose
/// blocks are such paragraphs or draw nothing. A float is out of flow, so
/// such a block takes no room of its own.
bool _holdsOnlyFloats(
  MarkdownBlockNode block, {
  required MarkdownOptions fallbackOptions,
}) {
  if ((block is! ParagraphNode &&
          block is! AlignedBlockNode &&
          block is! HtmlBlockNode) ||
      floatCountOf(block, fallbackOptions: fallbackOptions) == 0 ||
      block.omissions.isNotEmpty) {
    return false;
  }
  bool onlyFloatsOrEmpty(
    List<MarkdownBlockNode> children,
    MarkdownOptions options,
  ) {
    for (final MarkdownBlockNode child in children) {
      if (!isVisuallyEmptyBlock(
            child,
            showFrontmatter: false,
            fallbackOptions: options,
          ) &&
          !_holdsOnlyFloats(child, fallbackOptions: options)) {
        return false;
      }
    }
    return true;
  }

  return switch (block) {
    ParagraphNode() => !inlinesDrawLine(
      block.children,
      resolveHtml: true,
      softBreakAsHardBreak: fallbackOptions.softBreakAsHardBreak,
    ),
    AlignedBlockNode() => onlyFloatsOrEmpty(block.children, fallbackOptions),
    HtmlBlockNode() => () {
      final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
        block,
        fallbackOptions: fallbackOptions,
      );
      return omissionsOfFragment(fragment).isEmpty &&
          onlyFloatsOrEmpty(
            fragment.blocks,
            htmlBlockResolutionOptions(block, fallbackOptions),
          );
    }(),
    _ => false,
  };
}

/// With [restDraws] off, the rest of an HTML conversion that [block] carries
/// counts as no content, which tells whether [block]'s own builder draws
/// anything above that rest's notice.
bool _drawsNothing(
  MarkdownBlockNode block, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
  bool restDraws = true,
}) {
  switch (block) {
    case FrontmatterNode():
      return !showFrontmatter;
    case ParagraphNode():
      if (restDraws && block.omissions.isNotEmpty) {
        return false;
      }
      if (fallbackOptions != null &&
          fallbackOptions.resolveHtml &&
          floatCountOf(block, fallbackOptions: fallbackOptions) > 0) {
        return false;
      }
      return !inlinesDrawLine(
        block.children,
        resolveHtml: fallbackOptions?.resolveHtml ?? false,
        softBreakAsHardBreak: fallbackOptions?.softBreakAsHardBreak ?? false,
      );
    case AlignedBlockNode():
      if (restDraws && block.omissions.isNotEmpty) {
        return false;
      }
      return !VisibleBlocks(
        block.children,
        showFrontmatter: false,
        fallbackOptions: fallbackOptions,
      ).anyVisible(0, block.children.length);
    case HtmlBlockNode():
      final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
        block,
        fallbackOptions: fallbackOptions,
      );
      if (omissionsOfFragment(fragment).isNotEmpty) {
        return false;
      }
      final MarkdownOptions effectiveOptions = htmlBlockResolutionOptions(
        block,
        fallbackOptions ?? const MarkdownOptions(),
      );
      return !VisibleBlocks(
        fragment.blocks,
        showFrontmatter: false,
        fallbackOptions: effectiveOptions,
      ).anyVisible(0, fragment.blocks.length);
    case TableNode():
      if (tableColumnCount(block) > 0 ||
          (restDraws
              ? block.omissions.isNotEmpty
              : block.omittedRowCount > 0 || block.omittedColumnCount > 0)) {
        return false;
      }
      final List<List<MarkdownBlockNode>> captions = block.captions;
      if (captions.isEmpty) {
        return true;
      }
      for (final List<MarkdownBlockNode> caption in captions) {
        if (VisibleBlocks(
          caption,
          showFrontmatter: false,
          fallbackOptions: fallbackOptions,
        ).anyVisible(0, caption.length)) {
          return false;
        }
      }
      return true;
    case HeadingNode():
    case BlockQuoteNode():
    case AlertNode():
    case ListNode():
    case ListItemNode():
    case DetailsBlockNode():
    case FigureBlockNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
    case DefinitionListNode():
    case FootnoteDefinitionNode():
    case FootnoteSectionNode():
      return false;
  }
}

/// Lazy reader of which blocks in a sibling list draw content and face each
/// other for spacing.
///
/// Allocates no per-block table and scans no blocks at construction; each
/// query inspects only the blocks it needs through [canBeVisuallyEmptyBlock]
/// and caches evaluated candidate results lazily.
final class VisibleBlocks {
  /// Creates a lazy [VisibleBlocks] reader over [blocks].
  VisibleBlocks(
    this.blocks, {
    required this.showFrontmatter,
    this.fallbackOptions,
  });

  /// Sibling blocks read by this instance.
  final List<MarkdownBlockNode> blocks;

  /// Whether a [FrontmatterNode] in [blocks] counts as visible content.
  final bool showFrontmatter;

  /// Optional document options used when evaluating candidate blocks.
  final MarkdownOptions? fallbackOptions;

  Map<int, bool>? _checkedCandidates;
  int? _firstVisibleIndex;
  int? _lastVisibleIndex;

  /// Whether the block at [index] renders no visible content.
  bool isEmptyAt(int index) {
    final Map<int, bool>? checked = _checkedCandidates;
    if (checked != null && checked.containsKey(index)) {
      return checked[index]!;
    }
    final MarkdownBlockNode block = blocks[index];
    if (!canBeVisuallyEmptyBlock(block, showFrontmatter)) {
      return false;
    }
    final bool empty = isVisuallyEmptyBlock(
      block,
      showFrontmatter: showFrontmatter,
      fallbackOptions: fallbackOptions,
    );
    return (_checkedCandidates ??= <int, bool>{})[index] = empty;
  }

  /// Index of the first block in [blocks] that draws content, or `-1` when
  /// every block is visually empty.
  int get firstVisibleIndex {
    final int? cached = _firstVisibleIndex;
    if (cached != null) {
      return cached;
    }
    for (int i = 0; i < blocks.length; i++) {
      if (!isEmptyAt(i)) {
        return _firstVisibleIndex = i;
      }
    }
    return _firstVisibleIndex = -1;
  }

  /// Index of the last block in [blocks] that draws content, or `-1` when
  /// every block is visually empty.
  int get lastVisibleIndex {
    final int? cached = _lastVisibleIndex;
    if (cached != null) {
      return cached;
    }
    for (int i = blocks.length - 1; i >= 0; i--) {
      if (!isEmptyAt(i)) {
        return _lastVisibleIndex = i;
      }
    }
    return _lastVisibleIndex = -1;
  }

  /// Index of the first visible block strictly after [index], or
  /// `blocks.length` when none follows.
  int nextVisibleIndex(int index) {
    final int start = index < -1 ? 0 : index + 1;
    for (int j = start; j < blocks.length; j++) {
      if (!isEmptyAt(j)) {
        return j;
      }
    }
    return blocks.length;
  }

  /// Whether the block at [index] takes bottom spacing.
  ///
  /// A block whose only drawn content is floated images draws no line, so
  /// its margins collapse through it and it takes no gap of its own, unless
  /// no visible block comes before it: the gap above the block after it is
  /// then its own. So between two paragraphs around it there is one gap, and
  /// its float's top is the second paragraph's top.
  ///
  /// With [trailingSpacing], the last visible block takes the gap below it
  /// that its column gives it; a reader asking only whether the block takes
  /// a gap of its own, wherever it lies, passes `true`.
  ///
  /// Evaluates [isEmptyAt] before [lastVisibleIndex] so visually empty blocks
  /// never trigger a trailing scan.
  bool takesGapAfter(int index, {required bool trailingSpacing}) =>
      !isEmptyAt(index) &&
      (trailingSpacing || index < lastVisibleIndex) &&
      !(_holdsOnlyFloatsAt(index) && index > firstVisibleIndex);

  Map<int, bool>? _onlyFloats;

  /// Whether the block at [index] draws no line and holds a float, read
  /// once per index that holds a float.
  bool _holdsOnlyFloatsAt(int index) {
    final MarkdownOptions? options = fallbackOptions;
    if (options == null ||
        !options.resolveHtml ||
        floatCountOf(blocks[index], fallbackOptions: options) == 0) {
      return false;
    }
    final Map<int, bool> cache = _onlyFloats ??= <int, bool>{};
    return cache[index] ??= _holdsOnlyFloats(
      blocks[index],
      fallbackOptions: options,
    );
  }

  /// Whether any block in `[start, end)` draws content.
  ///
  /// Both bounds are clamped to `[0, blocks.length]`; omitting [end] scans
  /// through `blocks.length`.
  bool anyVisible([int start = 0, int? end]) {
    final int length = blocks.length;
    final int clampedStart = start.clamp(0, length);
    final int clampedEnd = (end ?? length).clamp(clampedStart, length);
    for (int i = clampedStart; i < clampedEnd; i++) {
      if (!isEmptyAt(i)) {
        return true;
      }
    }
    return false;
  }
}

bool _isPotentialNestedContainer(MarkdownBlockNode node) =>
    node is! ParagraphNode &&
    node is! HeadingNode &&
    node is! CodeBlockNode &&
    (node is! TableNode || tableHoldsBlocks(node)) &&
    node is! ThematicBreakNode &&
    node is! MathBlockNode &&
    node is! FrontmatterNode;

bool _cachedHasChildContainer(
  MarkdownBlockNode node,
  MarkdownOptions? fallbackOptions,
) {
  final _NestingFacts facts = _nestingFactsOf(
    node,
    fallbackOptions: fallbackOptions,
    countTopCheck: false,
  );
  return facts.hasChildContainer;
}

/// Fast single-child leaf check skipping [_nestingFactsOf] on 1-level leaf
/// containers while avoiding uncached linear scans across multi-block
/// containers.
bool _hasPotentialChildContainer(
  MarkdownBlockNode node, {
  MarkdownOptions? fallbackOptions,
}) {
  switch (node) {
    case AlignedBlockNode():
    case HtmlBlockNode():
    case FootnoteSectionNode():
      return true;
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      return false;
    case TableNode():
      return tableHoldsBlocks(node);
    case BlockQuoteNode(:final List<MarkdownBlockNode> children):
    case AlertNode(:final List<MarkdownBlockNode> children):
    case ListItemNode(:final List<MarkdownBlockNode> children):
    case DetailsBlockNode(:final List<MarkdownBlockNode> children):
    case FigureBlockNode(:final List<MarkdownBlockNode> children):
    case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
      if (children.isEmpty) {
        return false;
      }
      if (children.length == 1) {
        return _isPotentialNestedContainer(children.first);
      }
      return _cachedHasChildContainer(node, fallbackOptions);
    case ListNode(:final List<ListItemNode> items):
      if (items.isEmpty) {
        return false;
      }
      if (items.length == 1 && items.first.children.length <= 1) {
        return items.first.children.isNotEmpty &&
            _isPotentialNestedContainer(items.first.children.first);
      }
      return _cachedHasChildContainer(node, fallbackOptions);
    case DefinitionListNode(:final List<DefinitionGroup> groups):
      if (groups.length == 1 &&
          groups.first.definitions.length == 1 &&
          groups.first.definitions.first.length <= 1) {
        final List<MarkdownBlockNode> def = groups.first.definitions.first;
        return def.isNotEmpty && _isPotentialNestedContainer(def.first);
      }
      return _cachedHasChildContainer(node, fallbackOptions);
  }
}

/// Whether the container [node] nests deeply enough that a narrow view may
/// let a nested part of it scroll sideways, which only its layout and its
/// open details blocks decide; read under [fallbackOptions] as the renderer
/// reads it.
bool containerNestsDeeply(
  MarkdownBlockNode node, {
  MarkdownOptions? fallbackOptions,
}) => _nestingFactsOf(node, fallbackOptions: fallbackOptions).depth >= 3;

/// What a container nests with every details block in it open: its inset-bearing
/// container `depth` (clamped at `3`), whether it `holdsDetails` at any depth,
/// and whether it `hasChildContainer`.
typedef _NestingFacts = ({
  MarkdownOptions? options,
  int depth,
  bool holdsDetails,
  bool hasChildContainer,
});

final Expando<_NestingFacts> _nestingFactsExpando = Expando<_NestingFacts>();
final Expando<_NestingFacts> _countedTopCheckExpando = Expando<_NestingFacts>();

void _recordTopNestingCheck(MarkdownBlockNode node, _NestingFacts facts) {
  if (!facts.hasChildContainer) {
    return;
  }
  try {
    if (!identical(_countedTopCheckExpando[node.contentIdentity], facts)) {
      _countedTopCheckExpando[node.contentIdentity] = facts;
      debugDeepNestingCheckCount++;
    }
  } on ArgumentError {
    debugDeepNestingCheckCount++;
  }
}

_NestingFacts? _readCachedNestingFacts(
  MarkdownBlockNode node,
  MarkdownOptions? fallbackOptions,
) {
  _NestingFacts? cached;
  try {
    cached = _nestingFactsExpando[node.contentIdentity];
  } on ArgumentError {
    return null;
  }
  return cached != null && cached.options == fallbackOptions ? cached : null;
}

void _writeCachedNestingFacts(MarkdownBlockNode node, _NestingFacts facts) {
  try {
    _nestingFactsExpando[node.contentIdentity] = facts;
  } on ArgumentError {
    // Compile-time const nodes cannot host Expando values on all runtimes.
  }
}

/// Copies cached nesting facts from unchanged children of [previous] onto
/// matching children of [next] so streaming re-parses of open containers do
/// not re-walk unchanged prefix blocks.
void seedUnchangedNestingFacts(
  MarkdownBlockNode previous,
  MarkdownBlockNode next, {
  MarkdownOptions? fallbackOptions,
}) {
  if (identical(previous.contentIdentity, next.contentIdentity) ||
      previous.runtimeType != next.runtimeType ||
      _readCachedNestingFacts(next, fallbackOptions) != null) {
    return;
  }
  void seedPair(MarkdownBlockNode prevChild, MarkdownBlockNode nextChild) {
    if (identical(prevChild.contentIdentity, nextChild.contentIdentity) ||
        prevChild.runtimeType != nextChild.runtimeType ||
        _readCachedNestingFacts(nextChild, fallbackOptions) != null) {
      return;
    }
    final _NestingFacts? prevFacts = _readCachedNestingFacts(
      prevChild,
      fallbackOptions,
    );
    if (prevFacts != null &&
        prevChild.span.length == nextChild.span.length &&
        blockContentEqualsNoHash(prevChild, nextChild)) {
      _writeCachedNestingFacts(nextChild, prevFacts);
      return;
    }
    if (_isPotentialNestedContainer(nextChild)) {
      seedUnchangedNestingFacts(
        prevChild,
        nextChild,
        fallbackOptions: fallbackOptions,
      );
    }
  }

  void seedLists(
    List<MarkdownBlockNode> prevList,
    List<MarkdownBlockNode> nextList,
  ) {
    final int count = math.min(prevList.length, nextList.length);
    for (int i = 0; i < count; i++) {
      seedPair(prevList[i], nextList[i]);
    }
  }

  switch (previous) {
    case BlockQuoteNode(:final List<MarkdownBlockNode> children):
      if (next is BlockQuoteNode) {
        seedLists(children, next.children);
      }
    case AlertNode(:final List<MarkdownBlockNode> children):
      if (next is AlertNode) {
        seedLists(children, next.children);
      }
    case ListItemNode(:final List<MarkdownBlockNode> children):
      if (next is ListItemNode) {
        seedLists(children, next.children);
      }
    case DetailsBlockNode(:final List<MarkdownBlockNode> children):
      if (next is DetailsBlockNode) {
        seedLists(children, next.children);
      }
    case FigureBlockNode(:final List<MarkdownBlockNode> children):
      if (next is FigureBlockNode) {
        seedLists(children, next.children);
      }
    case AlignedBlockNode(:final List<MarkdownBlockNode> children):
      if (next is AlignedBlockNode) {
        seedLists(children, next.children);
      }
    case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
      if (next is FootnoteDefinitionNode) {
        seedLists(children, next.children);
      }
    case ListNode(:final List<ListItemNode> items):
      if (next is ListNode) {
        final List<ListItemNode> nextItems = next.items;
        final int count = math.min(items.length, nextItems.length);
        for (int i = 0; i < count; i++) {
          seedPair(items[i], nextItems[i]);
        }
      }
    case FootnoteSectionNode(:final List<FootnoteDefinitionNode> definitions):
      if (next is FootnoteSectionNode) {
        final List<FootnoteDefinitionNode> nextDefs = next.definitions;
        final int count = math.min(definitions.length, nextDefs.length);
        for (int i = 0; i < count; i++) {
          seedPair(definitions[i], nextDefs[i]);
        }
      }
    case DefinitionListNode(:final List<DefinitionGroup> groups):
      if (next is DefinitionListNode) {
        final List<DefinitionGroup> nextGroups = next.groups;
        final int groupCount = math.min(groups.length, nextGroups.length);
        for (int g = 0; g < groupCount; g++) {
          final List<List<MarkdownBlockNode>> prevDefs = groups[g].definitions;
          final List<List<MarkdownBlockNode>> nextDefs =
              nextGroups[g].definitions;
          final int defCount = math.min(prevDefs.length, nextDefs.length);
          for (int d = 0; d < defCount; d++) {
            seedLists(prevDefs[d], nextDefs[d]);
          }
        }
      }
    default:
      break;
  }
}

_NestingFacts _nestingFactsOf(
  MarkdownBlockNode node, {
  MarkdownOptions? fallbackOptions,
  bool countTopCheck = true,
}) {
  final _NestingFacts? cached = _readCachedNestingFacts(node, fallbackOptions);
  if (cached != null) {
    assert(() {
      if (countTopCheck) {
        _recordTopNestingCheck(node, cached);
      }
      return true;
    }());
    return cached;
  }
  assert(_countDeepNestingVisit());
  ({int depth, bool holdsDetails, bool hasContainer}) combineBlocks(
    List<MarkdownBlockNode> blocks,
  ) {
    int maxDepth = 0;
    bool anyDetails = false;
    bool anyContainer = false;
    for (int i = 0; i < blocks.length; i++) {
      final MarkdownBlockNode child = blocks[i];
      if (_isPotentialNestedContainer(child)) {
        anyContainer = true;
      }
      final _NestingFacts childFacts = _nestingFactsOf(
        child,
        fallbackOptions: fallbackOptions,
        countTopCheck: false,
      );
      if (childFacts.depth > maxDepth) {
        maxDepth = childFacts.depth;
      }
      if (childFacts.holdsDetails) {
        anyDetails = true;
      }
    }
    return (
      depth: maxDepth,
      holdsDetails: anyDetails,
      hasContainer: anyContainer,
    );
  }

  final int depth;
  final bool holdsDetails;
  final bool hasChildContainer;
  switch (node) {
    case BlockQuoteNode(:final List<MarkdownBlockNode> children):
    case AlertNode(:final List<MarkdownBlockNode> children):
    case ListItemNode(:final List<MarkdownBlockNode> children):
    case FigureBlockNode(:final List<MarkdownBlockNode> children):
    case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
      final ({int depth, bool holdsDetails, bool hasContainer}) combined =
          combineBlocks(children);
      depth = math.min(3, 1 + combined.depth);
      holdsDetails = combined.holdsDetails;
      hasChildContainer = combined.hasContainer;
    case DetailsBlockNode(:final List<MarkdownBlockNode> children):
      final ({int depth, bool holdsDetails, bool hasContainer}) combined =
          combineBlocks(children);
      depth = math.min(3, 1 + combined.depth);
      holdsDetails = true;
      hasChildContainer = combined.hasContainer;
    case ListNode(:final List<ListItemNode> items):
      int maxItemDepth = 1;
      bool anyDetails = false;
      bool anyContainer = false;
      for (int i = 0; i < items.length; i++) {
        final _NestingFacts itemFacts = _nestingFactsOf(
          items[i],
          fallbackOptions: fallbackOptions,
          countTopCheck: false,
        );
        if (itemFacts.depth > maxItemDepth) {
          maxItemDepth = itemFacts.depth;
        }
        if (itemFacts.holdsDetails) {
          anyDetails = true;
        }
        if (itemFacts.hasChildContainer) {
          anyContainer = true;
        }
      }
      depth = maxItemDepth;
      holdsDetails = anyDetails;
      hasChildContainer = anyContainer;
    case DefinitionListNode(:final List<DefinitionGroup> groups):
      int maxDefDepth = 0;
      bool anyDetails = false;
      bool anyContainer = false;
      for (int g = 0; g < groups.length; g++) {
        final List<List<MarkdownBlockNode>> defs = groups[g].definitions;
        for (int d = 0; d < defs.length; d++) {
          final ({int depth, bool holdsDetails, bool hasContainer}) combined =
              combineBlocks(defs[d]);
          if (combined.depth > maxDefDepth) {
            maxDefDepth = combined.depth;
          }
          if (combined.holdsDetails) {
            anyDetails = true;
          }
          if (combined.hasContainer) {
            anyContainer = true;
          }
        }
      }
      depth = math.min(3, 1 + maxDefDepth);
      holdsDetails = anyDetails;
      hasChildContainer = anyContainer;
    case AlignedBlockNode(:final List<MarkdownBlockNode> children):
      final ({int depth, bool holdsDetails, bool hasContainer}) combined =
          combineBlocks(children);
      depth = combined.depth;
      holdsDetails = combined.holdsDetails;
      hasChildContainer = true;
    case FootnoteSectionNode(:final List<FootnoteDefinitionNode> definitions):
      final ({int depth, bool holdsDetails, bool hasContainer}) combined =
          combineBlocks(definitions);
      depth = combined.depth;
      holdsDetails = combined.holdsDetails;
      hasChildContainer = true;
    case HtmlBlockNode():
      final ({int depth, bool holdsDetails, bool hasContainer}) combined =
          combineBlocks(
            resolveHtmlBlockForRender(
              node,
              fallbackOptions: fallbackOptions,
            ).blocks,
          );
      depth = combined.depth;
      holdsDetails = combined.holdsDetails;
      hasChildContainer = true;
    case TableNode():
      if (!tableHoldsBlocks(node)) {
        depth = 0;
        holdsDetails = false;
        hasChildContainer = false;
      } else {
        int maxCellDepth = 0;
        bool anyDetails = false;
        forEachChildBlockList(node, (List<MarkdownBlockNode> children) {
          final ({int depth, bool holdsDetails, bool hasContainer}) combined =
              combineBlocks(children);
          if (combined.depth > maxCellDepth) {
            maxCellDepth = combined.depth;
          }
          if (combined.holdsDetails) {
            anyDetails = true;
          }
        });
        depth = maxCellDepth;
        holdsDetails = anyDetails;
        hasChildContainer = true;
      }
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
    case ThematicBreakNode():
    case MathBlockNode():
      depth = 0;
      holdsDetails = false;
      hasChildContainer = false;
  }
  final _NestingFacts facts = (
    options: fallbackOptions,
    depth: depth,
    holdsDetails: holdsDetails,
    hasChildContainer: hasChildContainer,
  );
  _writeCachedNestingFacts(node, facts);
  assert(() {
    if (countTopCheck) {
      _recordTopNestingCheck(node, facts);
    }
    return true;
  }());
  return facts;
}

/// Whether more than [remaining] inset-bearing containers nest from [node]
/// down, itself counted.
///
/// The body of a details block counts while [disclosures] says it is open, and
/// always without [disclosures].
bool _hasDeepNesting(
  MarkdownBlockNode node, {
  int remaining = 2,
  MarkdownOptions? fallbackOptions,
  DetailsDisclosures? disclosures,
}) {
  final _NestingFacts facts = _nestingFactsOf(
    node,
    fallbackOptions: fallbackOptions,
    countTopCheck: false,
  );
  if (disclosures == null || !facts.holdsDetails) {
    return facts.depth > remaining;
  }
  assert(_countDeepNestingVisit());
  bool anyIn(List<MarkdownBlockNode> blocks, int remaining) {
    for (int i = 0; i < blocks.length; i++) {
      if (_hasDeepNesting(
        blocks[i],
        remaining: remaining,
        fallbackOptions: fallbackOptions,
        disclosures: disclosures,
      )) {
        return true;
      }
    }
    return false;
  }

  switch (node) {
    case BlockQuoteNode(:final List<MarkdownBlockNode> children):
    case AlertNode(:final List<MarkdownBlockNode> children):
    case ListItemNode(:final List<MarkdownBlockNode> children):
    case FigureBlockNode(:final List<MarkdownBlockNode> children):
    case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
      return remaining <= 0 || anyIn(children, remaining - 1);
    case DetailsBlockNode():
      return remaining <= 0 ||
          (disclosures.isOpen(node) && anyIn(node.children, remaining - 1));
    case ListNode():
      return remaining <= 0 ||
          node.items.any(
            (ListItemNode item) => anyIn(item.children, remaining - 1),
          );
    case DefinitionListNode():
      return remaining <= 0 ||
          node.groups.any(
            (DefinitionGroup group) => group.definitions.any(
              (List<MarkdownBlockNode> children) =>
                  anyIn(children, remaining - 1),
            ),
          );
    case AlignedBlockNode():
      return anyIn(node.children, remaining);
    case FootnoteSectionNode():
      return anyIn(node.definitions, remaining);
    case HtmlBlockNode():
      return anyIn(
        resolveHtmlBlockForRender(
          node,
          fallbackOptions: fallbackOptions,
        ).blocks,
        remaining,
      );
    case TableNode():
      if (!tableHoldsBlocks(node)) {
        return false;
      }
      bool found = false;
      forEachChildBlockList(node, (List<MarkdownBlockNode> children) {
        found = found || anyIn(children, remaining);
      });
      return found;
    case FrontmatterNode():
    case HeadingNode():
    case ParagraphNode():
    case CodeBlockNode():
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

/// The width a container's border takes inside its inset: [width] when the
/// theme draws a line that wide, and zero otherwise.
double _drawnBorderWidth(double width) => themeDrawsLine(width) ? width : 0.0;

/// The inset of a multi-block quote's box: its drawn start border and its own
/// padding, with [top] and [bottom] in place of
/// [MarkdownBlockMetrics.blockquotePaddingVertical] when given.
EdgeInsetsDirectional _blockQuoteContainerPadding(
  MarkdownBlockMetrics bm, {
  double? top,
  double? bottom,
}) {
  final double border = _drawnBorderWidth(bm.blockquoteBorderWidth);
  final double resolvedTop = top ?? bm.blockquotePaddingVertical;
  final double resolvedBottom = bottom ?? bm.blockquotePaddingVertical;
  if (border == 4.0 &&
      bm.blockquotePaddingStart == 14.0 &&
      bm.blockquotePaddingEnd == 12.0) {
    final EdgeInsetsDirectional? cached = switch ((
      resolvedTop,
      resolvedBottom,
    )) {
      (10.0, 10.0) => _defaultBlockQuoteContainerPadding,
      (0.0, 10.0) => _defaultBlockQuoteContainerPaddingNoTop,
      (10.0, 0.0) => _defaultBlockQuoteContainerPaddingNoBottom,
      (0.0, 0.0) => _defaultBlockQuoteContainerPaddingNoVertical,
      _ => null,
    };
    if (cached != null) {
      return cached;
    }
  }
  return EdgeInsetsDirectional.fromSTEB(
    border + bm.blockquotePaddingStart,
    resolvedTop,
    bm.blockquotePaddingEnd,
    resolvedBottom,
  );
}

/// The top and bottom padding of [node]'s box.
///
/// An edge whose visible child reaches a blockquote, directly or through the
/// blocks [blockEdgeChain] walks, takes no padding: the inner blockquote's
/// padding stands at that edge, so nested quote bars start and end together.
/// Every other edge, and both edges of a quote with no visible child, take
/// [MarkdownBlockMetrics.blockquotePaddingVertical].
///
/// [visible], when given, is the [VisibleBlocks] over [node]'s children built
/// with [showFrontmatter] and [fallbackOptions], the one the quote's column
/// reads; otherwise one is built here. Only its first and last visible
/// indexes are read.
({double top, double bottom}) blockquoteVerticalPadding(
  BlockQuoteNode node,
  MarkdownBlockMetrics bm, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
  VisibleBlocks? visible,
}) {
  final double padding = bm.blockquotePaddingVertical;
  final List<MarkdownBlockNode> children = visible?.blocks ?? node.children;
  assert(children.length == node.children.length);
  if (children.isEmpty) {
    return (top: padding, bottom: padding);
  }
  final VisibleBlocks reader =
      visible ??
      VisibleBlocks(
        children,
        showFrontmatter: showFrontmatter,
        fallbackOptions: fallbackOptions,
      );
  final int first = reader.firstVisibleIndex;
  if (first < 0) {
    return (top: padding, bottom: padding);
  }
  bool reachesQuote(int index, BlockEdge edge) =>
      blockEdgeChain(
            children[index],
            edge,
            showFrontmatter: showFrontmatter,
            fallbackOptions: fallbackOptions,
          ).last
          is BlockQuoteNode;
  return (
    top: reachesQuote(first, BlockEdge.top) ? 0.0 : padding,
    bottom: reachesQuote(reader.lastVisibleIndex, BlockEdge.bottom)
        ? 0.0
        : padding,
  );
}

/// The inset of an alert's card: its drawn start border and its own padding.
EdgeInsetsDirectional _alertContainerPadding(MarkdownBlockMetrics bm) {
  final double border = _drawnBorderWidth(bm.alertBorderWidth);
  return border == 4.0 &&
          bm.alertPaddingStart == 14.0 &&
          bm.alertPaddingEnd == 14.0 &&
          bm.alertPaddingTop == 10.0 &&
          bm.alertPaddingBottom == 12.0
      ? _defaultAlertPadding
      : EdgeInsetsDirectional.fromSTEB(
          border + bm.alertPaddingStart,
          bm.alertPaddingTop,
          bm.alertPaddingEnd,
          bm.alertPaddingBottom,
        );
}

/// The inset of a `<details>` card's outer box: its drawn border on every
/// side.
EdgeInsets _detailsCardPadding(MarkdownChromeMetrics chrome) {
  final double border = _drawnBorderWidth(chrome.cardBorderWidth);
  return border == 0.0
      ? EdgeInsets.zero
      : border == 1.0
      ? const EdgeInsets.all(1.0)
      : EdgeInsets.all(border);
}

/// The inset between an open `<details>` card's body and its blocks.
EdgeInsets _detailsBodyPadding(MarkdownChromeMetrics chrome) =>
    chrome.detailsBodyPadding == 12.0
    ? const EdgeInsets.all(12.0)
    : EdgeInsets.all(chrome.detailsBodyPadding);

/// The inset of a `<figure>` card: its drawn border and its own padding on
/// every side.
EdgeInsets _figureCardPadding(MarkdownChromeMetrics chrome) {
  final double inset =
      _drawnBorderWidth(chrome.cardBorderWidth) + chrome.figurePadding;
  return inset == 13.0 ? const EdgeInsets.all(13.0) : EdgeInsets.all(inset);
}

/// The indent of a definition under its term, with the space above it.
EdgeInsetsDirectional _definitionIndentPadding(MarkdownBlockMetrics bm) =>
    bm.definitionIndent == 16.0 && bm.definitionTopSpacing == 4.0
    ? _defaultDefinitionIndent
    : EdgeInsetsDirectional.only(
        start: bm.definitionIndent,
        top: bm.definitionTopSpacing,
      );

/// The inset of a definition's body: its drawn start bar and its own padding.
EdgeInsetsDirectional _definitionContentPadding(MarkdownBlockMetrics bm) {
  final double bar = _drawnBorderWidth(bm.definitionBarWidth);
  return bar == 2.0 && bm.definitionContentPaddingStart == 10.0
      ? _defaultDefinitionContentPadding
      : EdgeInsetsDirectional.only(
          start: bar + bm.definitionContentPaddingStart,
        );
}

/// Own horizontal inset consumed by [node] at its own nesting level, split
/// into the `fixed` portion that always remains (borders, start padding,
/// gutters) and the `yieldable` end padding that deep branches drop when
/// horizontal room is tight.
///
/// When [alertYields] is `false` (for a host-supplied
/// [MarkdownBuilderDelegates.alertBuilder] whose widget keeps its whole
/// padding), an [AlertNode]'s full horizontal inset is reported as `fixed`.
({double fixed, double yieldable}) containerHorizontalInsets(
  MarkdownBlockNode node,
  MarkdownThemeData theme,
  double fontSize,
  TextScaler textScaler, {
  bool alertYields = true,
}) {
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  return switch (node) {
    BlockQuoteNode() => (
      fixed:
          _drawnBorderWidth(bm.blockquoteBorderWidth) +
          bm.blockquotePaddingStart,
      yieldable: bm.blockquotePaddingEnd,
    ),
    AlertNode() =>
      alertYields
          ? (
              fixed:
                  _drawnBorderWidth(bm.alertBorderWidth) + bm.alertPaddingStart,
              yieldable: bm.alertPaddingEnd,
            )
          : (fixed: _alertContainerPadding(bm).horizontal, yieldable: 0.0),
    ListNode() => (
      fixed: _listOwnInset(node, theme, fontSize, textScaler),
      yieldable: 0.0,
    ),
    DefinitionListNode() => (
      fixed:
          _definitionIndentPadding(bm).horizontal +
          _definitionContentPadding(bm).horizontal,
      yieldable: 0.0,
    ),
    DetailsBlockNode() => (
      fixed:
          2.0 * _drawnBorderWidth(chrome.cardBorderWidth) +
          chrome.detailsBodyPadding,
      yieldable: chrome.detailsBodyPadding,
    ),
    FigureBlockNode() => (
      fixed:
          2.0 * _drawnBorderWidth(chrome.cardBorderWidth) +
          chrome.figurePadding,
      yieldable: chrome.figurePadding,
    ),
    FootnoteDefinitionNode() => (
      fixed: bm.footnoteGutterWidth + bm.footnoteGutterGap,
      yieldable: 0.0,
    ),
    _ => (fixed: 0.0, yieldable: 0.0),
  };
}

/// Which details blocks of a deep branch are open, and what opens and closes
/// them.
///
/// How deep the drawn part of a branch nests, and so whether its containers
/// give up end padding, depends on its open details blocks, so one owner
/// answers for the whole branch: the containers around a details block are
/// built from the state it draws.
abstract interface class DetailsDisclosures {
  /// Whether [node] draws its body.
  bool isOpen(DetailsBlockNode node);

  /// Opens [node] when it is closed, and closes it when it is open.
  void toggle(DetailsBlockNode node);

  /// Builds the whole branch again, after an open state changed.
  void rebuildBranch();
}

/// The horizontal room the containers of one deep branch need, measured once
/// for the branch: the single source of what every container in it reserves
/// for the ones below.
final class NestedInsetMemo {
  NestedInsetMemo._(
    this._fixedInsets, {
    required this.minContentWidth,
    required this.isDeep,
    this.disclosures,
  });

  /// The deepest total of fixed insets from a block down to any leaf, its own
  /// included, keyed by [MarkdownBlockNode.contentIdentity].
  final Map<Object, double> _fixedInsets;

  /// The least width the deepest content keeps, measured at the branch root,
  /// so blocks drawn at a smaller font size (such as footnote definitions)
  /// read the root's.
  final double minContentWidth;

  /// Whether the part of the branch that is drawn nests three or more
  /// inset-bearing levels.
  ///
  /// It is `false` only while closed details blocks fold the deeper part away.
  /// The containers then keep their end padding and never scroll, as in a
  /// shallow branch, but mount the same boxes, so a details block keeps its
  /// place in the tree, and its focus, as it opens and closes.
  final bool isDeep;

  /// The open states the branch was measured with, or `null` when it does not
  /// depend on any.
  final DetailsDisclosures? disclosures;

  /// Whether the drawn part of [node], a block of the branch, nests three or
  /// more inset-bearing levels, itself counted.
  bool drawsDeep(MarkdownBlockNode node, {MarkdownOptions? fallbackOptions}) =>
      containerNestsDeeply(node, fallbackOptions: fallbackOptions) &&
      (disclosures == null ||
          _hasDeepNesting(
            node,
            fallbackOptions: fallbackOptions,
            disclosures: disclosures,
          ));

  /// The deepest total of fixed insets from [node] down, its own included.
  double fixedInsetOf(MarkdownBlockNode node) =>
      _fixedInsets[node.contentIdentity]!;

  /// The width the content of [node] needs inside [ownFixed], its own fixed
  /// inset: the fixed insets below it and [minContentWidth].
  double requiredBelow(MarkdownBlockNode node, {required double ownFixed}) =>
      math.max(0.0, fixedInsetOf(node) - ownFixed) + minContentWidth;
}

/// The one bottom-up pass that measures the fixed insets of a branch.
final class _NestedInsetPass {
  _NestedInsetPass({
    required this.theme,
    required this.textScaler,
    required this.fallbackOptions,
    required this.alertYields,
    required this.disclosures,
  });

  final MarkdownThemeData theme;
  final TextScaler textScaler;
  final MarkdownOptions? fallbackOptions;

  /// Whether an alert gives up its end padding; when not, its whole inset is
  /// fixed.
  final bool alertYields;

  final DetailsDisclosures? disclosures;

  final Map<Object, double> fixedInsets = <Object, double>{};

  double _deepestOf(List<MarkdownBlockNode> blocks, double fontSize) {
    double deepest = 0.0;
    for (int i = 0; i < blocks.length; i++) {
      deepest = math.max(deepest, measure(blocks[i], fontSize));
    }
    return deepest;
  }

  /// The deepest total of fixed insets from [node], drawn at [fontSize], down
  /// to any leaf that is drawn: the body of a closed details block takes no
  /// room.
  double measure(MarkdownBlockNode node, double fontSize) {
    final double? existing = fixedInsets[node.contentIdentity];
    if (existing != null) {
      return existing;
    }
    double below = 0.0;
    switch (node) {
      case BlockQuoteNode(:final List<MarkdownBlockNode> children):
      case AlertNode(:final List<MarkdownBlockNode> children):
      case ListItemNode(:final List<MarkdownBlockNode> children):
      case AlignedBlockNode(:final List<MarkdownBlockNode> children):
      case FigureBlockNode(:final List<MarkdownBlockNode> children):
        below = _deepestOf(children, fontSize);
      case DetailsBlockNode():
        if (disclosures?.isOpen(node) ?? true) {
          below = _deepestOf(node.children, fontSize);
        }
      case ListNode():
        for (int i = 0; i < node.items.length; i++) {
          below = math.max(below, _deepestOf(node.items[i].children, fontSize));
        }
      case DefinitionListNode():
        for (final DefinitionGroup group in node.groups) {
          for (final List<MarkdownBlockNode> children in group.definitions) {
            below = math.max(below, _deepestOf(children, fontSize));
          }
        }
      case HtmlBlockNode():
        below = _deepestOf(
          resolveHtmlBlockForRender(
            node,
            fallbackOptions: fallbackOptions,
          ).blocks,
          fontSize,
        );
      case FootnoteSectionNode():
        below = _deepestOf(node.definitions, fontSize);
      case FootnoteDefinitionNode():
        below = _deepestOf(
          node.children,
          fontSize * theme.blockMetrics.footnoteFontScale,
        );
      case TableNode():
        if (tableHoldsBlocks(node)) {
          forEachChildBlockList(node, (List<MarkdownBlockNode> children) {
            below = math.max(below, _deepestOf(children, fontSize));
          });
        }
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case ThematicBreakNode():
      case MathBlockNode():
        break;
    }
    return fixedInsets[node.contentIdentity] =
        below +
        containerHorizontalInsets(
          node,
          theme,
          fontSize,
          textScaler,
          alertYields: alertYields,
        ).fixed;
  }
}

/// Measures the branch rooted at [node], or returns `null` when [node] has
/// fewer than three inset-bearing container levels, whatever details blocks in
/// it are open.
///
/// [disclosures] says which details blocks draw their bodies; without it, the
/// branch is measured with every one open.
NestedInsetMemo? nestedInsetMemoFor(
  MarkdownBlockNode node, {
  required MarkdownThemeData theme,
  required TextScaler textScaler,
  MarkdownOptions? fallbackOptions,
  bool alertYields = true,
  DetailsDisclosures? disclosures,
}) {
  if (!_hasPotentialChildContainer(node, fallbackOptions: fallbackOptions) ||
      !containerNestsDeeply(node, fallbackOptions: fallbackOptions)) {
    return null;
  }
  assert(() {
    debugNestedInsetPrePassCount++;
    return true;
  }());
  final _NestedInsetPass pass = _NestedInsetPass(
    theme: theme,
    textScaler: textScaler,
    fallbackOptions: fallbackOptions,
    alertYields: alertYields,
    disclosures: disclosures,
  )..measure(node, theme.fontSize);
  return NestedInsetMemo._(
    pass.fixedInsets,
    minContentWidth: theme.blockMetrics.effectiveMinNestedContentWidth(
      theme.fontSize,
      textScaler: textScaler,
    ),
    isDeep:
        disclosures == null ||
        _hasDeepNesting(
          node,
          fallbackOptions: fallbackOptions,
          disclosures: disclosures,
        ),
    disclosures: disclosures,
  );
}

/// Computes the horizontal-overflow activation threshold and expanded child
/// width for a nested container whose own fixed inset is [ownInset] and whose
/// fixed insets down to its deepest leaf are [totalInset].
({double triggerWidth, double expandedChildWidth})
nestedContainerOverflowThresholds({
  required double ownInset,
  required double totalInset,
  required double minContentWidth,
}) => (
  triggerWidth: ownInset + minContentWidth,
  expandedChildWidth: math.max(ownInset, totalInset) + minContentWidth,
);

/// The deep branch an item of an outermost list starts: the fixed-inset
/// [nestedInsetMemoFor] memo below the item, and the
/// [nestedContainerOverflowThresholds] of the item with its marker column.
typedef ListItemBranch = ({
  NestedInsetMemo memo,
  double triggerWidth,
  double expandedChildWidth,
});

/// The deep branch [item], an item of a list that is the outermost container,
/// starts beside a marker column [gutterWidth] wide (the marker and the gap
/// after it), or `null` when the list and the item's content hold fewer than
/// three inset-bearing levels.
ListItemBranch? listItemBranchFor(
  ListItemNode item, {
  required double gutterWidth,
  required MarkdownThemeData theme,
  required TextScaler textScaler,
  MarkdownOptions? fallbackOptions,
  bool alertYields = true,
  DetailsDisclosures? disclosures,
}) {
  final NestedInsetMemo? memo = nestedInsetMemoFor(
    item,
    theme: theme,
    textScaler: textScaler,
    fallbackOptions: fallbackOptions,
    alertYields: alertYields,
    disclosures: disclosures,
  );
  if (memo == null) {
    return null;
  }
  final ({double triggerWidth, double expandedChildWidth}) thresholds =
      nestedContainerOverflowThresholds(
        ownInset: gutterWidth,
        totalInset: gutterWidth + memo.fixedInsetOf(item),
        minContentWidth: memo.minContentWidth,
      );
  return (
    memo: memo,
    triggerWidth: thresholds.triggerWidth,
    expandedChildWidth: thresholds.expandedChildWidth,
  );
}

/// Resolves nested-container horizontal overflow activation and finite layout
/// width for direct canvas renderers using the branch root's [nestedInsetMemo].
///
/// Returns non-overflowing [availableWidth] whenever [insideContainerHScroll]
/// is `true` or [nestedInsetMemo] is `null`.
({bool overflows, double layoutWidth}) resolveCanvasNestedContainerOverflow({
  required MarkdownBlockNode node,
  required double availableWidth,
  required bool insideContainerHScroll,
  required NestedInsetMemo? nestedInsetMemo,
  required double ownFixed,
}) {
  if (insideContainerHScroll || nestedInsetMemo == null) {
    return (overflows: false, layoutWidth: availableWidth);
  }
  final ({double triggerWidth, double expandedChildWidth}) thresholds =
      nestedContainerOverflowThresholds(
        ownInset: ownFixed,
        totalInset: nestedInsetMemo.fixedInsetOf(node),
        minContentWidth: nestedInsetMemo.minContentWidth,
      );
  return resolveNestedContainerOverflowWidth(
    availableWidth: availableWidth,
    triggerWidth: thresholds.triggerWidth,
    expandedChildWidth: thresholds.expandedChildWidth,
  );
}

/// Builds the container [node] through [build], which gets the context to
/// build it with.
///
/// When [node] is the outermost container of a branch that holds details
/// blocks, the branch is built again as one of them opens or closes
/// ([_DetailsBranch]). [key] keys the widget that holds the branch then.
Widget _buildContainerBranch(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext,
  Widget Function(
    BuildContext context,
    MarkdownBlockRenderContext renderContext,
  )
  build, {
  Key? key,
}) {
  if (!_startsDetailsBranch(node, renderContext)) {
    return build(context, renderContext);
  }
  return _DetailsBranch(
    key: key,
    controller: renderContext.controller,
    isStream: renderContext.streamActiveListenable != null,
    build: (BuildContext context, DetailsDisclosures disclosures) => build(
      context,
      _ensureNestedInsetContext(
        context,
        node,
        renderContext.withDetailsDisclosures(disclosures),
        disclosures: disclosures,
      ),
    ),
  );
}

/// Whether [node] is the outermost container of a branch that holds details
/// blocks, so editing across the deep-nesting threshold keeps [_DetailsBranch]
/// mounted without swapping widget types.
bool _startsDetailsBranch(
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  if (renderContext.nestedInsetMemo != null ||
      renderContext.nestedInsetCheckedShallow ||
      renderContext.detailsDisclosures != null) {
    return false;
  }
  if (node is DetailsBlockNode) {
    return true;
  }
  final MarkdownOptions? options = renderContext.documentOptions;
  return _hasPotentialChildContainer(node, fallbackOptions: options) &&
      _nestingFactsOf(node, fallbackOptions: options).holdsDetails;
}

/// Holds a branch with details blocks in it, and builds the whole branch
/// again when one of them opens or closes.
///
/// With a [controller] the open states are the controller's; without one they
/// are kept here.
final class _DetailsBranch extends StatefulWidget {
  const _DetailsBranch({
    super.key,
    required this.controller,
    required this.isStream,
    required this.build,
  });

  final MarkdownController? controller;
  final bool isStream;

  /// Builds the branch as the given disclosures draw it.
  final Widget Function(BuildContext context, DetailsDisclosures disclosures)
  build;

  @override
  State<_DetailsBranch> createState() => _DetailsBranchState();
}

final class _DetailsBranchState extends State<_DetailsBranch>
    implements DetailsDisclosures {
  /// The states set without a controller, by details identity. One holds only
  /// while its details block says the same about how it starts out.
  final Map<String, ({bool initiallyOpen, bool isOpen})> _states =
      <String, ({bool initiallyOpen, bool isOpen})>{};

  String _stateKeyOf(DetailsBlockNode node) {
    if (widget.isStream && node.span != SourceSpan.zero) {
      return '${node.runtimeType}@${node.span.startOffset}';
    }
    return node.blockId;
  }

  @override
  bool isOpen(DetailsBlockNode node) {
    final MarkdownController? controller = widget.controller;
    if (controller != null) {
      return resolveControllerDetailsNodeOpen(controller, node);
    }
    final ({bool initiallyOpen, bool isOpen})? state =
        _states[_stateKeyOf(node)];
    return state != null && state.initiallyOpen == node.initiallyOpen
        ? state.isOpen
        : node.initiallyOpen;
  }

  @override
  void toggle(DetailsBlockNode node) {
    final bool open = !isOpen(node);
    final MarkdownController? controller = widget.controller;
    if (controller != null) {
      controller.setDetailsOpen(node.blockId, open);
      return;
    }
    setState(() {
      _states[_stateKeyOf(node)] = (
        initiallyOpen: node.initiallyOpen,
        isOpen: open,
      );
    });
  }

  @override
  void rebuildBranch() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) => widget.build(context, this);
}

DetailsDisclosures? _disclosuresOf(MarkdownBlockRenderContext renderContext) =>
    renderContext.detailsDisclosures ??
    renderContext.nestedInsetMemo?.disclosures;

/// Builds the mounted details block of [context] again after its open state
/// changed, together with the branch whose containers measure its body.
void rebuildDetailsBlock(BuildContext context) {
  if (!context.mounted) {
    return;
  }
  final Element element = context as Element;
  final Widget widget = element.widget;
  final DetailsDisclosures? disclosures = widget is _MarkdownDetailsBlock
      ? _disclosuresOf(widget.renderContext)
      : null;
  if (disclosures != null) {
    disclosures.rebuildBranch();
  } else {
    element.markNeedsBuild();
  }
}

MarkdownBlockRenderContext _ensureNestedInsetContext(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  DetailsDisclosures? disclosures,
}) {
  if (renderContext.nestedInsetMemo != null ||
      renderContext.nestedInsetCheckedShallow) {
    return renderContext;
  }
  if (!_hasPotentialChildContainer(
    node,
    fallbackOptions: renderContext.documentOptions,
  )) {
    return renderContext;
  }
  final MarkdownRenderEnvironment resolvedEnv =
      renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
  final NestedInsetMemo? memo = nestedInsetMemoFor(
    node,
    theme: renderContext.theme,
    textScaler: resolvedEnv.textScaler,
    fallbackOptions: renderContext.documentOptions,
    alertYields: renderContext.delegates.alertBuilder == null,
    disclosures: disclosures,
  );
  if (memo == null) {
    return renderContext.withShallowNestedSubtree();
  }
  return renderContext.withNestedInsetMemo(memo);
}

/// Returns the [MarkdownFlowYieldSpec] for [node] in a deep container branch,
/// or `null` when [renderContext] is not in memo mode or the part of the
/// branch that is drawn is shallow.
MarkdownFlowYieldSpec? _yieldSpecFor(
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  required double ownFixed,
  required double decisionFixed,
  required double decisionYieldable,
}) {
  final NestedInsetMemo? memo = renderContext.nestedInsetMemo;
  if (memo == null || !memo.isDeep) {
    return null;
  }
  return (
    decisionFixed: decisionFixed,
    decisionYieldable: decisionYieldable,
    requiredBelow: memo.requiredBelow(node, ownFixed: ownFixed),
    shrinkToFit: renderContext.insideInlineList,
  );
}

/// Wraps [child], the box of the container [node], in the overflow box of a
/// deep branch, or returns it unwrapped when [renderContext] is not in memo
/// mode or lies inside an inline list, whose own box decides for all it holds
/// ([MarkdownBlockRenderContext.insideInlineList]).
Widget _maybeWrapNestedContainerOverflow(
  BuildContext context,
  MarkdownBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  required double ownInset,
  MarkdownRenderEnvironment? env,
  required Widget child,
}) {
  final NestedInsetMemo? memo = renderContext.nestedInsetMemo;
  if (memo == null || renderContext.insideInlineList) {
    return child;
  }
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownRenderEnvironment resolvedEnv =
      env ??
      renderContext.environment ??
      MarkdownRenderEnvironment.resolve(context);
  final ({double triggerWidth, double expandedChildWidth}) thresholds =
      nestedContainerOverflowThresholds(
        ownInset: ownInset,
        totalInset: memo.fixedInsetOf(node),
        minContentWidth: memo.minContentWidth,
      );
  return nestedContainerOverflowBox(
    textDirection: resolvedEnv.textDirection,
    theme: theme,
    showScrollbar: renderContext.renderOptions.horizontalScrollbar,
    scrolls: memo.isDeep,
    triggerWidth: thresholds.triggerWidth,
    expandedChildWidth: thresholds.expandedChildWidth,
    child: child,
  );
}

/// A run of the consecutive blocks `start` to `end` of a column that open
/// the same live `link` of one HTML `<a>`, and the render context its
/// members are built with, inside that link.
typedef _BlockLinkRun = ({
  int start,
  int end,
  _BlockLink link,
  MarkdownBlockRenderContext memberContext,
});

/// The runs of two or more consecutive [blocks] that open the identical live
/// link entry under [renderContext], or `null` when there are none.
///
/// The converter shares one entry across the blocks of one `<a>`, so the
/// entry's identity decides membership: two sibling `<a>` elements with the
/// same attributes stay two links. A run extends only across a pair
/// [blocksMayShareBlockLink] holds for, the rule the row table keeps runs
/// in one row by.
List<_BlockLinkRun>? _blockLinkRuns(
  List<MarkdownBlockNode> blocks,
  MarkdownBlockRenderContext renderContext,
  VisibleBlocks visible,
) {
  List<_BlockLinkRun>? runs;
  _BlockLink? open;
  int start = 0;
  void close(int end) {
    final _BlockLink? link = open;
    if (link == null || end <= start) {
      return;
    }
    // A run that draws nothing takes no target: each member is then built
    // alone, and a member that draws nothing takes none either.
    if (!visible.anyVisible(start, end + 1)) {
      return;
    }
    (runs ??= <_BlockLinkRun>[]).add((
      start: start,
      end: end,
      link: link,
      memberContext: renderContext.withHtmlInherited(
        enclosingBlockLink: link.entry,
        inheritedHeadingLevel: renderContext.inheritedHeadingLevel,
        inheritedWrapperStyle: renderContext.inheritedWrapperStyle,
        mountedWrapperAnchors: renderContext.mountedWrapperAnchors,
      ),
    ));
  }

  for (int i = 0; i < blocks.length; i++) {
    final _BlockLink? link = _activeBlockLinkOf(blocks[i], renderContext);
    if (link != null &&
        open != null &&
        identical(link.entry, open.entry) &&
        blocksMayShareBlockLink(blocks[i - 1], blocks[i])) {
      continue;
    }
    close(i - 1);
    open = link;
    start = i;
  }
  close(blocks.length - 1);
  return runs;
}

/// The column of [children], each link run of [runs] drawn with its
/// children, the gaps between them included, inside one block link target.
///
/// [owners] holds, for each child, the index in [blocks] of the first block
/// it draws (a child may draw a footnote inline group of several), or -1 for
/// a gap; it is read only when [runs] is not `null`. No child draws blocks
/// of two runs, or of a run and of none. The first-baseline child stays the
/// same block.
Widget _linkRunColumn(
  List<Widget> children,
  int firstBaselineChildIndex, {
  required List<MarkdownBlockNode> blocks,
  required List<_BlockLinkRun>? runs,
  required List<int>? owners,
  required MarkdownThemeData theme,
  required CrossAxisAlignment crossAxisAlignment,
  required TextDirection? textDirection,
  required bool mayReceiveFloats,
}) {
  if (runs == null) {
    return FirstChildBaselineColumn(
      crossAxisAlignment: crossAxisAlignment,
      textDirection: textDirection,
      mainAxisSize: MainAxisSize.min,
      firstBaselineChildIndex: firstBaselineChildIndex,
      mayReceiveFloats: mayReceiveFloats,
      children: children,
    );
  }
  final List<int> drawn = owners!;
  final List<Widget> grouped = <Widget>[];
  int groupedBaseline = 0;
  int r = 0;
  int c = 0;
  while (c < children.length) {
    if (r < runs.length && drawn[c] == runs[r].start) {
      final _BlockLinkRun run = runs[r++];
      // The run's last child: the last one before the first child that
      // draws a block after the run, its gaps left out.
      int last = c;
      while (last + 1 < drawn.length && drawn[last + 1] <= run.end) {
        last++;
      }
      while (drawn[last] < 0) {
        last--;
      }
      final bool holdsBaseline =
          firstBaselineChildIndex >= c && firstBaselineChildIndex <= last;
      if (holdsBaseline) {
        groupedBaseline = grouped.length;
      }
      grouped.add(
        MarkdownBlockLinkTarget(
          key: ValueKey<(String, Type)>((
            blocks[run.start].blockId,
            MarkdownBlockLinkTarget,
          )),
          destination: run.link.destination,
          title: run.link.entry.title,
          onTap: run.link.onTap,
          theme: theme,
          child: FirstChildBaselineColumn(
            crossAxisAlignment: crossAxisAlignment,
            textDirection: textDirection,
            mainAxisSize: MainAxisSize.min,
            firstBaselineChildIndex: holdsBaseline
                ? firstBaselineChildIndex - c
                : 0,
            mayReceiveFloats: mayReceiveFloats,
            children: children.sublist(c, last + 1),
          ),
        ),
      );
      c = last + 1;
      continue;
    }
    if (c == firstBaselineChildIndex) {
      groupedBaseline = grouped.length;
    }
    grouped.add(children[c]);
    c++;
  }
  return FirstChildBaselineColumn(
    crossAxisAlignment: crossAxisAlignment,
    textDirection: textDirection,
    mainAxisSize: MainAxisSize.min,
    firstBaselineChildIndex: groupedBaseline,
    mayReceiveFloats: mayReceiveFloats,
    children: grouped,
  );
}

/// Builds the consecutive top-level [blocks] one sliver row holds because
/// they may share one link ([blocksMayShareBlockLink]): one column with
/// [gapAfter] below each block but the last, in which each run of them that
/// opens the same live link of one HTML `<a>` is drawn inside one block link
/// target, as a container's column draws it, so the run is one Tab stop and
/// one link node.
///
/// [buildMember] builds the block at an index of [blocks] with the render
/// context it is given: inside its run's link, so it opens no target of its
/// own, or [renderContext] for a block in no run. [memberFacts] gives what
/// else a member's widget reads, so a row rebuilt for a content change
/// hands back each member whose content, context and facts are unchanged.
Widget buildMarkdownLinkRunRow(
  BuildContext context,
  List<MarkdownBlockNode> blocks,
  MarkdownBlockRenderContext renderContext, {
  required double Function(int index) gapAfter,
  required Widget Function(int index, MarkdownBlockRenderContext memberContext)
  buildMember,
  Object? Function(int index)? memberFacts,
}) {
  final VisibleBlocks visible = VisibleBlocks(
    blocks,
    showFrontmatter: false,
    fallbackOptions: renderContext.documentOptions,
  );
  final List<_BlockLinkRun>? runs = _blockLinkRuns(
    blocks,
    renderContext,
    visible,
  );
  final List<int>? runOfBlock = runs == null
      ? null
      : List<int>.filled(blocks.length, -1);
  if (runs != null) {
    for (int r = 0; r < runs.length; r++) {
      for (int i = runs[r].start; i <= runs[r].end; i++) {
        runOfBlock![i] = r;
      }
    }
  }
  final int firstVisible = math.max(0, visible.firstVisibleIndex);
  final List<Widget> children = <Widget>[];
  final List<int>? owners = runs == null ? null : <int>[];
  int baseline = 0;
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode block = blocks[i];
    final int run = runOfBlock == null ? -1 : runOfBlock[i];
    final MarkdownBlockRenderContext memberContext = run < 0
        ? renderContext
        : runs![run].memberContext;
    if (i == firstVisible) {
      baseline = children.length;
    }
    owners?.add(i);
    children.add(
      KeyedSubtree(
        key: ValueKey<String>(block.blockId),
        child: _buildNestedBlock(
          memberContext,
          block,
          memberFacts?.call(i),
          () => buildMember(i, memberContext),
        ),
      ),
    );
    final double gap = i < blocks.length - 1 ? gapAfter(i) : 0.0;
    if (gap > 0.0) {
      owners?.add(-1);
      children.add(SizedBox(height: gap));
    }
  }
  return _linkRunColumn(
    children,
    baseline,
    blocks: blocks,
    runs: runs,
    owners: owners,
    theme: renderContext.theme,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    textDirection: null,
    mayReceiveFloats: renderContext.mayReceiveFloats,
  );
}

/// The part of a block split into sliver rows that one row builds, read by
/// the block's builder in place of the whole block.
@immutable
final class MarkdownRowSlice {
  /// Creates the slice of the children [start] to [end] of a split block.
  const MarkdownRowSlice({
    required this.start,
    required this.end,
    required this.opens,
    required this.closes,
    this.notices = const <MarkdownOmission>[],
    this.inner,
    this.listPlan,
  });

  /// Index of the first child the row builds, among the block's row
  /// children.
  final int start;

  /// Index of the last child the row builds (equal to [start] unless the row
  /// is a run of children that share one link).
  final int end;

  /// Whether the row is the block's first row, which mounts the block's
  /// anchors.
  final bool opens;

  /// Whether the row is the block's last row, which draws what the block
  /// draws below its children.
  final bool closes;

  /// The omissions the block draws below its children on this row, in
  /// order: empty unless [closes]. The block's builder draws them after the
  /// row's children, inside the block's own wrappers and at the places it
  /// draws them when built whole.
  final List<MarkdownOmission> notices;

  /// The slice of the child at [start] when that child splits too, or
  /// `null` when the row builds its children whole.
  final MarkdownRowSlice? inner;

  /// The plan of the list's items when the block is a list, whose item
  /// [start] the row builds.
  final MarkdownListRowPlan? listPlan;
}

/// The vertical spacing a column gives its blocks: the gap below each
/// block, the extra space above the block after a lineless heading-group
/// lead, and the block whose first baseline is the column's.
///
/// One owner for a column built whole and for the rows of a container split
/// into rows, so each row sits where the whole column puts its blocks.
final class MarkdownColumnGaps {
  MarkdownColumnGaps._(
    this._after,
    this._extraTop,
    this.firstBaselineBlock,
    this.hasEmpty,
  );

  final Float64List _after;
  final Float64List? _extraTop;

  /// Index of the block whose first baseline is the column's.
  final int firstBaselineBlock;

  /// Whether some block of the column draws nothing.
  final bool hasEmpty;

  /// Number of blocks.
  int get length => _after.length;

  /// Space below block [index]: between it and the next block, or, for the
  /// last block, below the column's last block.
  double after(int index) => _after[index];

  /// Space above block [index] beyond its own.
  double extraTopOf(int index) => _extraTop?[index] ?? 0.0;

  /// Whether [other] spaces every block exactly as this does.
  bool sameAs(MarkdownColumnGaps other) {
    if (identical(this, other)) {
      return true;
    }
    if (firstBaselineBlock != other.firstBaselineBlock ||
        hasEmpty != other.hasEmpty ||
        _after.length != other._after.length) {
      return false;
    }
    for (int i = 0; i < _after.length; i++) {
      if (_after[i] != other._after[i] ||
          extraTopOf(i) != other.extraTopOf(i)) {
        return false;
      }
    }
    return true;
  }
}

/// What a column of [blocks] reads of them to place them: its gap rule,
/// which blocks lead a split heading group, and the gaps it gives.
final class _ColumnFacts {
  _ColumnFacts(
    this.blocks,
    this.renderContext, {
    required double? spacing,
    required bool? inListItemTight,
    required MarkdownOptions? fallbackOptions,
    required bool buildsSoleBlockAlone,
    required VisibleBlocks? visibleBlocks,
    required this.isMarginTransparentContainer,
  }) : fallbackOptions = fallbackOptions ?? renderContext.documentOptions,
       gapContext = inListItemTight != null
           ? BlockGapContext.listItemChild(
               itemTight: inListItemTight,
               theme: renderContext.theme,
             )
           : BlockGapContext.blockContainer(
               spacing ??
                   renderContext.theme.blockSpacing *
                       renderContext
                           .theme
                           .blockMetrics
                           .nestedBlockSpacingFactor,
               theme: renderContext.theme,
             ) {
    visible =
        visibleBlocks ??
        (buildsSoleBlockAlone
            ? null
            : VisibleBlocks(
                blocks,
                showFrontmatter: false,
                fallbackOptions: this.fallbackOptions,
              ));
  }

  final List<MarkdownBlockNode> blocks;
  final MarkdownBlockRenderContext renderContext;
  final MarkdownOptions? fallbackOptions;
  final BlockGapContext gapContext;
  final bool isMarginTransparentContainer;

  /// The emptiness reader of [blocks], or `null` for a column that builds
  /// its one block alone ([_columnBuildsSoleBlockAlone]).
  late final VisibleBlocks? visible;

  bool isSplitLeadHeadingAt(int index) {
    final MarkdownBlockNode block = blocks[index];
    if (block is! HeadingNode) {
      return false;
    }
    if (index + 1 < blocks.length &&
        htmlInheritedContextOf(blocks[index + 1])?.headingLevel ==
            block.level) {
      return true;
    }
    final VisibleBlocks? reader = visible;
    if (reader != null) {
      final int next = reader.nextVisibleIndex(index);
      if (next < blocks.length &&
          htmlInheritedContextOf(blocks[next])?.headingLevel == block.level) {
        return true;
      }
    }
    return false;
  }

  bool isLinelessSplitLeadHeadingAt(int index) {
    if (!isSplitLeadHeadingAt(index)) {
      return false;
    }
    final HeadingNode heading = blocks[index] as HeadingNode;
    return !inlinesDrawLine(
      heading.children,
      resolveHtml: renderContext.resolveHtml,
      softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
    );
  }

  double linelessLeadTopPadding(int leadIndex) {
    final MarkdownThemeData theme = renderContext.theme;
    return headingChromeOf(
      (blocks[leadIndex] as HeadingNode).level,
      theme.blockMetrics,
      theme,
    ).topPadding;
  }

  double _gap(
    MarkdownBlockNode? above,
    List<MarkdownBlockNode> between,
    MarkdownBlockNode? below,
  ) => blockGap(
    gapContext,
    above,
    between,
    below,
    fallbackOptions: fallbackOptions,
  );

  late final MarkdownColumnGaps gaps = _readGaps();

  MarkdownColumnGaps _readGaps() {
    final int n = blocks.length;
    final Float64List after = Float64List(n);
    Float64List? extra;
    void setExtra(int index, double value) {
      if (value != 0.0) {
        (extra ??= Float64List(n))[index] = value;
      }
    }

    final VisibleBlocks? reader = visible;
    if (reader == null) {
      return MarkdownColumnGaps._(after, null, 0, false);
    }
    bool hasEmpty = false;
    for (int i = 0; i < n; i++) {
      if (reader.isEmptyAt(i)) {
        hasEmpty = true;
        break;
      }
    }
    int firstBaseline = 0;
    if (!hasEmpty) {
      for (int i = 0; i < n - 1; i++) {
        after[i] =
            isLinelessSplitLeadHeadingAt(i) ||
                !reader.takesGapAfter(i, trailingSpacing: false)
            ? 0.0
            : _gap(blocks[i], const <MarkdownBlockNode>[], blocks[i + 1]);
        if (i > 0 && isLinelessSplitLeadHeadingAt(i - 1)) {
          setExtra(i, linelessLeadTopPadding(i - 1));
        }
      }
      if (n > 1 && isLinelessSplitLeadHeadingAt(n - 2)) {
        setExtra(n - 1, linelessLeadTopPadding(n - 2));
      }
      while (firstBaseline < n - 1 &&
          isLinelessSplitLeadHeadingAt(firstBaseline)) {
        firstBaseline++;
      }
      return MarkdownColumnGaps._(after, extra, firstBaseline, false);
    }
    final int firstVisible = reader.firstVisibleIndex;
    if (firstVisible < 0) {
      if (!isMarginTransparentContainer) {
        after[n - 1] = _gap(null, blocks, null);
      }
      return MarkdownColumnGaps._(after, null, 0, true);
    }
    if (firstVisible > 0) {
      after[firstVisible - 1] = _gap(
        null,
        blocks.sublist(0, firstVisible),
        blocks[firstVisible],
      );
    }
    bool found = false;
    int current = firstVisible;
    double pending = 0.0;
    while (current < n) {
      final bool isLinelessLead = isLinelessSplitLeadHeadingAt(current);
      if (!found && !isLinelessLead) {
        firstBaseline = current;
        found = true;
      }
      if (!isLinelessLead) {
        setExtra(current, pending);
        pending = 0.0;
      } else {
        pending += linelessLeadTopPadding(current);
      }
      final int next = reader.nextVisibleIndex(current);
      if (next < n) {
        after[next - 1] =
            isLinelessLead ||
                !reader.takesGapAfter(current, trailingSpacing: false)
            ? 0.0
            : _gap(
                blocks[current],
                next > current + 1
                    ? blocks.sublist(current + 1, next)
                    : const <MarkdownBlockNode>[],
                blocks[next],
              );
        current = next;
      } else {
        // The gap the empty blocks after the last visible one leave, which
        // that block takes as its own.
        if (current + 1 < n &&
            reader.takesGapAfter(current, trailingSpacing: true)) {
          after[n - 1] = _gap(
            blocks[current],
            blocks.sublist(current + 1),
            null,
          );
        }
        break;
      }
    }
    return MarkdownColumnGaps._(after, extra, firstBaseline, true);
  }
}

/// Whether a column of [blocks] builds its one block alone, at the column's
/// full width, in place of a column around it.
///
/// It does for one block with no direction of its own whose cross alignment
/// stretches it or puts it at the start, where the full width places it the
/// same. A centred or end-aligned column keeps its column, so a block narrower
/// than the column (a table that shrinks to fit) sits in its middle or at its
/// end, as a browser places a table inside `<div align="center">` or
/// `<div align="right">`.
bool _columnBuildsSoleBlockAlone(
  List<MarkdownBlockNode> blocks, {
  required CrossAxisAlignment crossAxisAlignment,
  required TextDirection? textDirection,
}) =>
    blocks.length == 1 &&
    _columnBuildsSoleChildAlone(
      crossAxisAlignment: crossAxisAlignment,
      textDirection: textDirection,
    );

/// Whether a column with [crossAxisAlignment] and [textDirection] builds its
/// one child alone, with no column around it.
bool _columnBuildsSoleChildAlone({
  required CrossAxisAlignment crossAxisAlignment,
  required TextDirection? textDirection,
}) =>
    textDirection == null &&
    (crossAxisAlignment == CrossAxisAlignment.stretch ||
        crossAxisAlignment == CrossAxisAlignment.start);

/// Lays [blocks] out in a column with the gaps [blockGap] gives between the
/// blocks that draw content ([MarkdownColumnGaps]).
///
/// [visibleBlocks], when given, is the [VisibleBlocks] over [blocks] built
/// with `showFrontmatter: false` and the column's fallback options; the
/// column reads it in place of building its own, so a container that reads
/// its edge children from the same reader runs each emptiness check once.
///
/// With [slice], the column holds only the blocks of one sliver row of a
/// split container, placed as the whole column places them, the gaps
/// between them included and the gap below the last left to the row.
///
/// Inside a footnote ([MarkdownBlockRenderContext.inFootnote]), each
/// footnote inline group of [blocks] ([_footnoteInlineGroupsOf]) is one
/// child of the column, built by [_buildFootnoteInlineGroup], with the gap
/// after its last block below it. [trailingBackLinks] are the definition's
/// back-links, which follow the group that ends [blocks] in its text run;
/// the caller passes them only when [blocks] ends in a bullet list that
/// joins a group ([_joinsFootnoteInlineGroupAsList]).
Widget _buildBlockColumn(
  BuildContext context,
  List<MarkdownBlockNode> blocks,
  MarkdownBlockRenderContext renderContext, {
  double? spacing,
  CrossAxisAlignment crossAxisAlignment = CrossAxisAlignment.stretch,
  TextDirection? textDirection,
  MarkdownOptions? fallbackOptions,
  Widget Function(
    BuildContext context,
    MarkdownBlockNode block,
    MarkdownBlockRenderContext renderContext, {
    bool suppressHeadingDivider,
    bool suppressHeadingTopPadding,
    MarkdownRowSlice? slice,
  })?
  childBuilder,
  Object? reuseFacts,
  bool? inListItemTight,
  bool isMarginTransparentContainer = false,
  VisibleBlocks? visibleBlocks,
  MarkdownRowSlice? slice,
  FootnoteBackLinkRun? trailingBackLinks,
}) {
  if (blocks.isEmpty) {
    return const SizedBox.shrink();
  }
  assert(visibleBlocks == null || identical(visibleBlocks.blocks, blocks));
  // The emptiness reader of a column of two or more blocks, which never
  // builds its one block alone.
  final VisibleBlocks? visible = blocks.length > 1
      ? visibleBlocks ??
            VisibleBlocks(
              blocks,
              showFrontmatter: false,
              fallbackOptions: fallbackOptions ?? renderContext.documentOptions,
            )
      : visibleBlocks;

  // Each run of two or more blocks that open the same live link of one HTML
  // `<a>` is drawn inside one block link target, its members built inside
  // that link so none opens it again. A row of a split container holds a
  // run whole or none of it.
  List<_BlockLinkRun>? linkRuns = blocks.length > 1
      ? _blockLinkRuns(blocks, renderContext, visible!)
      : null;
  if (linkRuns != null && slice != null) {
    final List<_BlockLinkRun> inSlice = <_BlockLinkRun>[
      for (final _BlockLinkRun run in linkRuns)
        if (run.start >= slice.start && run.end <= slice.end) run,
    ];
    linkRuns = inSlice.isEmpty ? null : inSlice;
  }
  List<int>? runOfBlock;
  if (linkRuns != null) {
    runOfBlock = List<int>.filled(blocks.length, -1);
    for (int r = 0; r < linkRuns.length; r++) {
      for (int i = linkRuns[r].start; i <= linkRuns[r].end; i++) {
        runOfBlock[i] = r;
      }
    }
  }
  MarkdownBlockRenderContext contextOf(int index) {
    final int run = runOfBlock == null ? -1 : runOfBlock[index];
    return run < 0 ? renderContext : linkRuns![run].memberContext;
  }

  final List<_FootnoteInlineGroup>? inlineGroups =
      renderContext.inFootnote && slice == null && childBuilder == null
      ? _footnoteInlineGroupsOf(
          blocks,
          tightItem: inListItemTight ?? false,
          runOfBlock: runOfBlock,
        )
      : null;
  assert(
    trailingBackLinks == null ||
        (inlineGroups != null && inlineGroups.last.end == blocks.length - 1),
    'The back-links join only a footnote inline group that ends the column.',
  );
  if (inlineGroups != null &&
      linkRuns == null &&
      inlineGroups.length == 1 &&
      inlineGroups.single.start == 0 &&
      inlineGroups.single.end == blocks.length - 1 &&
      _columnBuildsSoleChildAlone(
        crossAxisAlignment: crossAxisAlignment,
        textDirection: textDirection,
      )) {
    return _buildFootnoteInlineGroup(
      context,
      blocks,
      inlineGroups.single,
      renderContext,
      trailingBackLinks: trailingBackLinks,
    );
  }
  final bool buildsSoleBlockAlone =
      inlineGroups == null &&
      _columnBuildsSoleBlockAlone(
        blocks,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: textDirection,
      );
  final _ColumnFacts facts = _ColumnFacts(
    blocks,
    renderContext,
    spacing: spacing,
    inListItemTight: inListItemTight,
    fallbackOptions: fallbackOptions,
    buildsSoleBlockAlone: buildsSoleBlockAlone,
    visibleBlocks: visible,
    isMarginTransparentContainer: isMarginTransparentContainer,
  );
  final MarkdownThemeData theme = renderContext.theme;

  Widget buildChildAt(int index, {double extraTopPadding = 0.0}) {
    final MarkdownBlockNode block = blocks[index];
    final MarkdownBlockRenderContext childContext = contextOf(index);
    final bool suppressDivider = facts.isSplitLeadHeadingAt(index);
    final bool suppressTopPadding =
        suppressDivider && facts.isLinelessSplitLeadHeadingAt(index);
    final MarkdownRowSlice? inner = slice != null && index == slice.start
        ? slice.inner
        : null;
    if (inner != null) {
      // A split child is built for this row alone, outside the nested
      // reuse slot, and takes the space above it on its first row only.
      final Widget part = childBuilder != null
          ? childBuilder(
              context,
              block,
              childContext,
              suppressHeadingDivider: suppressDivider,
              suppressHeadingTopPadding: suppressTopPadding,
              slice: inner,
            )
          : buildMarkdownBlockWidget(
              context,
              block,
              childContext,
              suppressHeadingDivider: suppressDivider,
              suppressHeadingTopPadding: suppressTopPadding,
              slice: inner,
            );
      return extraTopPadding > 0.0 && inner.opens
          ? MarkdownFlowPadding(
              padding: EdgeInsets.only(top: extraTopPadding),
              child: part,
            )
          : part;
    }
    final Object? effectiveFacts =
        !suppressDivider && !suppressTopPadding && extraTopPadding == 0.0
        ? reuseFacts
        : (reuseFacts, suppressDivider, suppressTopPadding, extraTopPadding);
    return _buildNestedBlock(childContext, block, effectiveFacts, () {
      final Widget built = childBuilder != null
          ? childBuilder(
              context,
              block,
              childContext,
              suppressHeadingDivider: suppressDivider,
              suppressHeadingTopPadding: suppressTopPadding,
            )
          : buildMarkdownBlockWidget(
              context,
              block,
              childContext,
              suppressHeadingDivider: suppressDivider,
              suppressHeadingTopPadding: suppressTopPadding,
            );
      return extraTopPadding > 0.0
          ? MarkdownFlowPadding(
              padding: EdgeInsets.only(top: extraTopPadding),
              child: built,
            )
          : built;
    });
  }

  if (buildsSoleBlockAlone) {
    return buildChildAt(0);
  }

  // The first block each child of the column draws, or -1 for a gap, kept
  // only when link runs group children.
  final List<int>? childBlocks = linkRuns == null ? null : <int>[];
  void addBlockChild(List<Widget> into, int index, Widget child) {
    childBlocks?.add(index);
    into.add(
      KeyedSubtree(
        key: ValueKey<String>(_nestedBlockViewId(blocks[index], renderContext)),
        child: child,
      ),
    );
  }

  void addGap(List<Widget> into, double height) {
    childBlocks?.add(-1);
    into.add(SizedBox(height: height));
  }

  Widget columnOf(List<Widget> children, int firstBaselineChildIndex) =>
      _linkRunColumn(
        children,
        firstBaselineChildIndex,
        blocks: blocks,
        runs: linkRuns,
        owners: childBlocks,
        theme: theme,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: textDirection,
        mayReceiveFloats: renderContext.mayReceiveFloats,
      );

  final MarkdownColumnGaps gaps = facts.gaps;
  if (slice != null) {
    final List<Widget> children = <Widget>[];
    int baseline = 0;
    for (int i = slice.start; i <= slice.end; i++) {
      if (i == gaps.firstBaselineBlock) {
        baseline = children.length;
      }
      addBlockChild(
        children,
        i,
        buildChildAt(i, extraTopPadding: gaps.extraTopOf(i)),
      );
      final double g = gaps.after(i);
      if (i < slice.end && g > 0.0) {
        addGap(children, g);
      }
    }
    return columnOf(children, baseline);
  }
  if (!gaps.hasEmpty && inlineGroups == null) {
    if (blocks.length == 1) {
      return FirstChildBaselineColumn(
        crossAxisAlignment: crossAxisAlignment,
        textDirection: textDirection,
        mainAxisSize: MainAxisSize.min,
        mayReceiveFloats: renderContext.mayReceiveFloats,
        children: <Widget>[
          KeyedSubtree(
            key: ValueKey<String>(
              _nestedBlockViewId(blocks.first, renderContext),
            ),
            child: buildChildAt(0),
          ),
        ],
      );
    }
    final double firstGap = gaps.after(0);
    bool uniform = true;
    for (int i = 1; i < blocks.length - 1 && uniform; i++) {
      uniform = gaps.after(i) == firstGap;
    }
    if (uniform && linkRuns == null) {
      return FirstChildBaselineColumn(
        crossAxisAlignment: crossAxisAlignment,
        textDirection: textDirection,
        mainAxisSize: MainAxisSize.min,
        spacing: firstGap,
        firstBaselineChildIndex: gaps.firstBaselineBlock,
        mayReceiveFloats: renderContext.mayReceiveFloats,
        children: <Widget>[
          for (int i = 0; i < blocks.length; i++)
            KeyedSubtree(
              key: ValueKey<String>(
                _nestedBlockViewId(blocks[i], renderContext),
              ),
              child: buildChildAt(i, extraTopPadding: gaps.extraTopOf(i)),
            ),
        ],
      );
    }
  }
  final List<Widget> children = <Widget>[];
  int firstBaselineChildIndex = 0;
  int nextGroup = 0;
  for (int i = 0; i < blocks.length; i++) {
    final _FootnoteInlineGroup? group =
        inlineGroups != null &&
            nextGroup < inlineGroups.length &&
            inlineGroups[nextGroup].start == i
        ? inlineGroups[nextGroup++]
        : null;
    final int last = group?.end ?? i;
    if (gaps.firstBaselineBlock >= i && gaps.firstBaselineBlock <= last) {
      firstBaselineChildIndex = children.length;
    }
    if (group == null) {
      addBlockChild(
        children,
        i,
        buildChildAt(i, extraTopPadding: gaps.extraTopOf(i)),
      );
    } else {
      final Widget built = _buildFootnoteInlineGroup(
        context,
        blocks,
        group,
        contextOf(i),
        trailingBackLinks: last == blocks.length - 1 ? trailingBackLinks : null,
      );
      final double extraTop = gaps.extraTopOf(i);
      addBlockChild(
        children,
        i,
        extraTop > 0.0
            ? MarkdownFlowPadding(
                padding: EdgeInsets.only(top: extraTop),
                child: built,
              )
            : built,
      );
      i = last;
    }
    final double g = gaps.after(i);
    if (g > 0.0) {
      addGap(children, g);
    }
  }
  return columnOf(children, firstBaselineChildIndex);
}

/// A maximal run of a footnote column's blocks drawn as one inline
/// formatting context, as GitHub's stylesheet draws a bullet list in a
/// footnote: blocks [start] to [end], the first of them a tight list item's
/// text when [hasText], every other one a bullet list drawn as an inline
/// block.
@immutable
final class _FootnoteInlineGroup {
  const _FootnoteInlineGroup(this.start, this.end, {required this.hasText});

  /// The index of the group's first block.
  final int start;

  /// The index of the group's last block, a bullet list.
  final int end;

  /// Whether the block at [start] is a tight item's text.
  final bool hasText;
}

/// Whether [block] is a bullet list that joins a footnote inline group: a
/// list [isFootnoteInlineBlockList] draws as an inline block.
///
/// An HTML wrapper the list carries (an enclosing `<a>` or text-level
/// element of an HTML block) is built around the list inside its inline
/// block, as the block builder builds it anywhere else.
bool _joinsFootnoteInlineGroupAsList(MarkdownBlockNode block) =>
    block is ListNode &&
    // ignore: invalid_use_of_internal_member
    isFootnoteInlineBlockList(block, inFootnote: true);

/// The footnote inline groups of [blocks], the children of one container
/// inside a footnote, or `null` when they hold none: each maximal run of
/// bullet lists that join a group ([_joinsFootnoteInlineGroupAsList]),
/// preceded, when [tightItem] (the blocks are a tight list item's children),
/// by the item's text paragraph just before the run.
///
/// A loose item's paragraph is a paragraph of its own, as GitHub writes a
/// `<p>` for it, so it is not joined.
///
/// [runOfBlock] holds, for each block, the index of the column's link run
/// ([_blockLinkRuns]) it belongs to, or -1; `null` when the column has none.
/// A group is one child of the column, and a run is drawn inside one block
/// link target around whole children, so a group holds blocks of one run,
/// or of none, and ends where the run does.
List<_FootnoteInlineGroup>? _footnoteInlineGroupsOf(
  List<MarkdownBlockNode> blocks, {
  required bool tightItem,
  List<int>? runOfBlock,
}) {
  bool sameRun(int a, int b) =>
      runOfBlock == null || runOfBlock[a] == runOfBlock[b];
  List<_FootnoteInlineGroup>? groups;
  int i = 0;
  while (i < blocks.length) {
    if (!_joinsFootnoteInlineGroupAsList(blocks[i])) {
      i++;
      continue;
    }
    int end = i;
    while (end + 1 < blocks.length &&
        _joinsFootnoteInlineGroupAsList(blocks[end + 1]) &&
        sameRun(end, end + 1)) {
      end++;
    }
    final bool hasText =
        tightItem &&
        i > 0 &&
        blocks[i - 1] is ParagraphNode &&
        sameRun(i - 1, i);
    (groups ??= <_FootnoteInlineGroup>[]).add(
      _FootnoteInlineGroup(hasText ? i - 1 : i, end, hasText: hasText),
    );
    i = end + 1;
  }
  return groups;
}

/// Builds [group] of [blocks] with [renderContext], the context of the
/// column's child it is (its link run's member context when it lies in
/// one): one text leaf through [buildFastOrRichInlineText] holding the
/// item's text, when the group has one, and then each bullet list as an
/// inline block ([MarkdownInlineText.inlineBlocks]), followed by
/// [trailingBackLinks] in the same run.
///
/// Each list is built by the block builder inside its inline block, where
/// its own HTML wrappers are built around it, as anywhere else, and its
/// selectables register with the paragraph's own selection delegate, so
/// copy places them inside the paragraph's placeholders. The item's text
/// carries the wrappers of the list around the item, which that list's
/// build has resolved into [renderContext], and keeps its paragraph's
/// nested block scope around the whole group.
Widget _buildFootnoteInlineGroup(
  BuildContext context,
  List<MarkdownBlockNode> blocks,
  _FootnoteInlineGroup group,
  MarkdownBlockRenderContext renderContext, {
  FootnoteBackLinkRun? trailingBackLinks,
}) {
  final ParagraphNode? text = group.hasText
      ? blocks[group.start] as ParagraphNode
      : null;
  final List<Widget> lists = <Widget>[
    for (
      int i = group.hasText ? group.start + 1 : group.start;
      i <= group.end;
      i++
    )
      _footnoteInlineList(
        blocks[i],
        // An inline block holds its own floats and lets none in.
        renderContext.mayReceiveFloats
            ? renderContext.copyWith(mayReceiveFloats: false)
            : renderContext,
      ),
  ];
  final MarkdownThemeData theme = renderContext.theme;
  final int? headingLevel = renderContext.inheritedHeadingLevel;
  final Widget leaf = buildFastOrRichInlineText(
    context,
    mayReceiveFloats: renderContext.mayReceiveFloats,
    nodes: text?.children ?? const <MarkdownInlineNode>[],
    baseStyle: headingLevel != null
        ? theme.headingTextStyle(headingLevel)
        : theme.bodyTextStyle(),
    theme: theme,
    delegates: renderContext.delegates,
    urlPolicy: renderContext.urlPolicy,
    controller: renderContext.controller,
    textAlign: renderContext.textAlign,
    remoteImagesApproved: renderContext.remoteImagesApproved,
    onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
    environment: renderContext.environment,
    effectiveStyleOverride: headingLevel != null
        ? null
        : renderContext.resolvedBodyStyle,
    backLinkRun: trailingBackLinks,
    inlineBlocks: lists,
    positionSpan: renderContext.inlinePositionSpan,
    resolveHtml: renderContext.resolveHtml,
    lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
    softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
    insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
  );
  return text == null ? leaf : _wrapNestedBlockScope(renderContext, text, leaf);
}

/// The bullet list [list] of a footnote inline group, built inside its
/// inline block with the selection registrar found there, the enclosing
/// paragraph's own selection delegate when the view is selectable.
///
/// The outermost inline list that nests three or more containers deep, itself
/// counted, is one box that scrolls sideways when the line it stands on leaves
/// its text too little width ([inlineListOverflowBox]). A shallower list wraps
/// its text and never scrolls, also in a branch another list makes deep. What
/// any of them holds is built with
/// [MarkdownBlockRenderContext.insideInlineList].
Widget _footnoteInlineList(
  MarkdownBlockNode list,
  MarkdownBlockRenderContext renderContext,
) => Builder(
  key: ValueKey<String>(_nestedBlockViewId(list, renderContext)),
  builder: (BuildContext inner) {
    // The footnote definition around the list is its branch's outermost
    // container or lies inside it, so it measures the branch first.
    assert(
      renderContext.nestedInsetMemo != null ||
          renderContext.nestedInsetCheckedShallow,
      'A footnote definition decides on its branch before its lists are built.',
    );
    final NestedInsetMemo? memo = renderContext.nestedInsetMemo;
    final Widget built = buildMarkdownBlockWidget(
      inner,
      list,
      (memo == null
              ? renderContext
              : renderContext.copyWith(insideInlineList: true))
          .withSelectionRegistrar(SelectionContainer.maybeOf(inner)),
    );
    final MarkdownOptions? options = renderContext.documentOptions;
    if (memo == null ||
        renderContext.insideInlineList ||
        !containerNestsDeeply(list, fallbackOptions: options)) {
      return built;
    }
    return inlineListOverflowBox(
      textDirection:
          (renderContext.environment ??
                  MarkdownRenderEnvironment.resolve(inner))
              .textDirection,
      theme: renderContext.theme,
      showScrollbar: renderContext.renderOptions.horizontalScrollbar,
      requiredWidth: memo.drawsDeep(list, fallbackOptions: options)
          ? memo.requiredBelow(list, ownFixed: 0.0)
          : 0.0,
      leastTextWidth: memo.minContentWidth,
      child: built,
    );
  },
);

/// The gaps of the column [container] lays its row children out in, built
/// with [renderContext] as the context reaching [container]: one owner with
/// the column its builder builds.
MarkdownColumnGaps _containerColumnGapsOf(
  MarkdownBlockNode container,
  MarkdownBlockRenderContext renderContext, {
  required CrossAxisAlignment crossAxisAlignment,
  required TextDirection? textDirection,
}) {
  final _ContainerColumn column = _containerColumnOf(container, renderContext);
  return _ColumnFacts(
    column.blocks,
    renderContext,
    spacing: column.spacing,
    inListItemTight: null,
    fallbackOptions: column.fallbackOptions,
    buildsSoleBlockAlone: _columnBuildsSoleBlockAlone(
      column.blocks,
      crossAxisAlignment: crossAxisAlignment,
      textDirection: textDirection,
    ),
    visibleBlocks: null,
    isMarginTransparentContainer: true,
  ).gaps;
}

/// The blocks a container that splits into rows lays out in its column, and
/// the spacing and fallback options that column takes: an aligned
/// container's children, or an HTML block's resolved blocks.
typedef _ContainerColumn = ({
  List<MarkdownBlockNode> blocks,
  double? spacing,
  MarkdownOptions? fallbackOptions,
});

_ContainerColumn _containerColumnOf(
  MarkdownBlockNode container,
  MarkdownBlockRenderContext renderContext,
) => switch (container) {
  AlignedBlockNode() => (
    blocks: container.children,
    spacing: null,
    fallbackOptions: renderContext.documentOptions,
  ),
  HtmlBlockNode() => (
    blocks: resolveHtmlBlockForRender(
      container,
      fallbackOptions: renderContext.documentOptions,
    ).blocks,
    spacing: renderContext.theme.blockSpacing,
    fallbackOptions: htmlBlockResolutionOptions(
      container,
      renderContext.documentOptions ?? const MarkdownOptions(),
    ),
  ),
  _ => throw ArgumentError.value(container, 'container', 'not a container'),
};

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
        border: themeBorderAll(theme.border, chrome.cardBorderWidth),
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
  bool suppressDivider = false,
  bool suppressTopPadding = false,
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
  final FastTextChrome baseChrome = headingChromeOf(node.level, bm, theme);
  final FastTextChrome chrome = suppressTopPadding
      ? FastTextChrome.none
      : (suppressDivider
            ? FastTextChrome(topPadding: baseChrome.topPadding)
            : baseChrome);
  final Widget? linelessHeading = inlineLeafFor(
    context,
    nodes: node.children,
    chrome: chrome,
    mayReceiveFloats: renderContext.mayReceiveFloats,
    controller: renderContext.controller,
    environment: renderContext.environment,
    resolveHtml: renderContext.resolveHtml,
    lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
    softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
    run: (
      baseStyle: theme.headingTextStyle(node.level),
      theme: theme,
      delegates: renderContext.delegates,
      urlPolicy: renderContext.urlPolicy,
      textAlign: renderContext.textAlign,
      remoteImagesApproved: renderContext.remoteImagesApproved,
      onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
      positionSpan: renderContext.inlinePositionSpan,
      selectionToken: _selectionTokenOf(node, renderContext),
      insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
    ),
  );
  final Widget headingCore;
  if (linelessHeading != null) {
    headingCore = linelessHeading;
  } else if (canBuildFastSimpleInlines(node.children)) {
    final MarkdownRenderEnvironment env =
        renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
    final TextStyle effectiveStyle = env.resolveTextStyle(
      theme.headingTextStyle(node.level),
    );
    final ({InlineSpan span, String plainText, Int32List? codeTabOffsets})
    built = buildFastSimpleInlineSpan(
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
      chrome: chrome,
      selectionToken: _selectionTokenOf(node, renderContext),
      tables: built.codeTabOffsets == null
          ? InlineRunTables.empty
          : InlineRunTables(codeTabOffsets: built.codeTabOffsets),
    );
  } else {
    final Color? ruleColor = chrome.dividerColor;
    headingCore = MarkdownFlowPadding(
      padding: EdgeInsets.only(top: chrome.topPadding),
      child: FirstChildBaselineColumn(
        mayReceiveFloats: renderContext.mayReceiveFloats,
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
            lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
            softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
            insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
            selectionToken: _selectionTokenOf(node, renderContext),
          ),
          if (ruleColor != null) ..._headingRuleWidgets(chrome, ruleColor),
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
  final int? headingLevel = renderContext.inheritedHeadingLevel;
  final TextStyle baseStyle = headingLevel != null
      ? theme.headingTextStyle(headingLevel)
      : theme.bodyTextStyle();
  final TextStyle? effectiveStyleOverride = headingLevel != null
      ? null
      : renderContext.resolvedBodyStyle;
  if (node.children.length == 1) {
    final MarkdownInlineNode single = node.children.first;
    final String? singleAlign = switch (single) {
      ImageNode(:final String? align) => align,
      PictureInlineNode(:final String? align) => align,
      _ => null,
    };
    // A floated image goes to the flow text, which lays it out out of the
    // line; any other image alone in its paragraph is aligned as the text.
    if ((single is ImageNode || single is PictureInlineNode) &&
        floatSideOf(singleAlign) == null) {
      final TextStyle paragraphStyle =
          effectiveStyleOverride ??
          (renderContext.environment ??
                  MarkdownRenderEnvironment.resolve(context))
              .resolveTextStyle(baseStyle);
      if (single is ImageNode) {
        return Align(
          alignment: _alignmentForTextAlign(renderContext.textAlign),
          child: buildMarkdownImageWidget(
            context: context,
            node: single,
            theme: theme,
            delegates: renderContext.delegates,
            urlPolicy: renderContext.urlPolicy,
            remoteImagesApproved: renderContext.remoteImagesApproved,
            onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
            textStyle: paragraphStyle,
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
          alignment: _alignmentForTextAlign(renderContext.textAlign),
          child: buildMarkdownImageWidget(
            context: context,
            node: syntheticImage,
            theme: theme,
            delegates: renderContext.delegates,
            urlPolicy: renderContext.urlPolicy,
            remoteImagesApproved: renderContext.remoteImagesApproved,
            onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
            textStyle: paragraphStyle,
          ),
        );
      }
    }
  }

  return buildFastOrRichInlineText(
    context,
    mayReceiveFloats: renderContext.mayReceiveFloats,
    nodes: node.children,
    baseStyle: baseStyle,
    theme: theme,
    delegates: renderContext.delegates,
    urlPolicy: renderContext.urlPolicy,
    controller: renderContext.controller,
    textAlign: renderContext.textAlign,
    remoteImagesApproved: renderContext.remoteImagesApproved,
    onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
    environment: renderContext.environment,
    effectiveStyleOverride: effectiveStyleOverride,
    positionSpan: renderContext.inlinePositionSpan,
    resolveHtml: renderContext.resolveHtml,
    lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
    softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
    insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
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
      isMermaidFence(node, options: renderContext.documentOptions)) {
    final ValueListenable<bool>? streamActiveListenable =
        renderContext.streamActiveListenable;
    final bool isStreamingIncomplete =
        node.isFenced &&
        !node.isFenceClosed &&
        (streamActiveListenable?.value ?? false);
    return BuiltInMermaidDiagram(
      key: ValueKey<String>(
        'mermaid-${_nestedBlockViewId(node, renderContext)}',
      ),
      node: node,
      theme: renderContext.theme,
      isStreamingIncomplete: isStreamingIncomplete,
      streamActiveListenable: streamActiveListenable,
      onTapMermaid: renderContext.delegates.onTapMermaid,
      diagramViewer: renderContext.renderOptions.diagramViewer,
    );
  }

  return _MarkdownCodeBlock(
    key: ValueKey<String>('code-${_nestedBlockViewId(node, renderContext)}'),
    node: node,
    theme: renderContext.theme,
    environment: renderContext.environment,
    selectionToken: _selectionTokenOf(node, renderContext),
    showHorizontalScrollbar: renderContext.renderOptions.horizontalScrollbar,
    inheritedTextStyle: renderContext.inheritedWrapperStyle,
  );
}

final class _ConsumerCodeBlockHost extends StatelessWidget {
  const _ConsumerCodeBlockHost({
    required this.node,
    required this.renderContext,
    this.ambientDefaultTextStyle,
  });

  final CodeBlockNode node;
  final MarkdownBlockRenderContext renderContext;
  final DefaultTextStyle? ambientDefaultTextStyle;

  Widget _wrapDefaultFallback(Widget fallback) {
    final DefaultTextStyle? ambient = ambientDefaultTextStyle;
    if (ambient == null) {
      return fallback;
    }
    return DefaultTextStyle(
      style: ambient.style,
      textAlign: ambient.textAlign,
      softWrap: ambient.softWrap,
      overflow: ambient.overflow,
      maxLines: ambient.maxLines,
      textWidthBasis: ambient.textWidthBasis,
      textHeightBehavior: ambient.textHeightBehavior,
      child: fallback,
    );
  }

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
        isMermaidFence(node, options: renderContext.documentOptions)) {
      return _wrapDefaultFallback(_buildDefaultCodeBlock(node, renderContext));
    }

    final MarkdownCodeBlockBuilder? codeBuilder =
        renderContext.delegates.codeBlockBuilder;
    if (codeBuilder != null) {
      return codeBuilder(context, node);
    }

    return _wrapDefaultFallback(_buildDefaultCodeBlock(node, renderContext));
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
    this.inheritedTextStyle,
  });

  final CodeBlockNode node;
  final MarkdownThemeData theme;
  final MarkdownRenderEnvironment? environment;
  final Object? selectionToken;
  final bool showHorizontalScrollbar;
  final TextStyle? inheritedTextStyle;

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
    unawaited(
      Clipboard.setData(ClipboardData(text: fencedBlockCopyText(widget.node))),
    );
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
        fontWeight: codeBadgeFontWeight,
        fontStyle: FontStyle.normal,
        decoration: TextDecoration.none,
        fontFamily: theme.effectiveCodeFontFamily,
        fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
      ),
    );
    final String copyLabel = _copied ? 'Copied' : 'Copy';
    final TextStyle copyStyle = env.resolveTextStyle(
      TextStyle(
        color: _copied ? theme.accent : theme.muted,
        fontSize: theme.fontSize * chrome.codeCopyFontScale,
        fontWeight: codeCopyFontWeight,
        fontStyle: FontStyle.normal,
        decoration: TextDecoration.none,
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
          bottom: themeBorderSide(theme.border, chrome.cardBorderWidth),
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
    final TextStyle baseCodeStyle = widget.inheritedTextStyle == null
        ? theme.codeTextStyle()
        : theme.codeTextStyle().merge(widget.inheritedTextStyle);
    final TextStyle codeStyle = env.resolveTextStyle(baseCodeStyle);

    return _CodeCardBox(
      borderWidth: _drawnBorderWidth(chrome.cardBorderWidth),
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: theme.codeBackground,
          borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
          border: themeBorderAll(theme.border, chrome.cardBorderWidth),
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
                // The code style already holds the text-spacing overrides, so
                // the tab stops count them and no later merge replaces a tab's
                // letter spacing.
                span: applyMarkdownCodeTabStops(
                  TextSpan(text: trimmed, style: codeStyle),
                  textScaler: env.textScaler,
                  textDirection: env.textDirection,
                ),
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
                codeTabStops: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Proxy box around a built-in code card that exposes the card's
/// [MarkdownLeastWidthBox] demand through its `Container` wrapper without
/// altering baseline opacity.
final class _CodeCardBox extends SingleChildRenderObjectWidget {
  const _CodeCardBox({required this.borderWidth, required Widget super.child});

  final double borderWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCodeCardBox(borderWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCodeCardBox renderObject,
  ) {
    renderObject.borderWidth = borderWidth;
  }
}

/// Render box for [_CodeCardBox] reporting twice [borderWidth] plus the larger
/// of the header row's least width and the code overflow box's least width.
final class _RenderCodeCardBox extends RenderProxyBox
    implements MarkdownLeastWidthBox {
  _RenderCodeCardBox(this._borderWidth);

  double _borderWidth;

  double get borderWidth => _borderWidth;

  set borderWidth(double value) {
    if (_borderWidth == value) {
      return;
    }
    _borderWidth = value;
  }

  @override
  double leastWidthFor(double leastTextWidth) {
    RenderBox? current = child;
    while (current != null && current is! RenderFlex) {
      if (current is RenderObjectWithChildMixin<RenderBox>) {
        current = (current as RenderObjectWithChildMixin<RenderBox>).child;
      } else {
        current = null;
      }
    }
    if (current is! RenderFlex) {
      return getMaxIntrinsicWidth(double.infinity);
    }
    double inner = 0.0;
    RenderBox? section = current.firstChild;
    while (section != null) {
      inner = math.max(inner, markdownLeastWidthOf(section, leastTextWidth));
      section = current.childAfter(section);
    }
    return 2.0 * _borderWidth + inner;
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
  final MarkdownThemeData quoteTheme = markdownContainerTheme(
    theme,
    foreground: theme.effectiveBlockquoteForeground,
  );
  if (effectiveContext.nestedInsetMemo == null &&
      effectiveContext.nestedBlockWrap & 2 == 0 &&
      effectiveContext.inheritedHeadingLevel == null &&
      node.children.length == 1 &&
      node.children.first is ParagraphNode &&
      htmlInheritedContextOf(node.children.first) == null) {
    final ParagraphNode para = node.children.first as ParagraphNode;
    final TextDirection direction =
        effectiveContext.environment?.textDirection ??
        Directionality.maybeOf(context) ??
        TextDirection.ltr;
    final EdgeInsetsDirectional quotePadding = _blockQuoteContainerPadding(bm);
    final EdgeInsetsGeometry fastPadding =
        identical(quotePadding, _defaultBlockQuoteContainerPadding)
        ? (direction == TextDirection.rtl
              ? _defaultBlockQuoteFastPaddingRtl
              : _defaultBlockQuoteFastPaddingLtr)
        : quotePadding;
    final FastTextChrome quoteChrome = FastTextChrome(
      contentPadding: fastPadding,
      backgroundColor: theme.effectiveBlockquoteBackground,
      startBorderColor: theme.effectiveBlockquoteBorder,
      startBorderWidth: bm.blockquoteBorderWidth,
      expandWidth: true,
    );
    final Widget? linelessQuote = inlineLeafFor(
      context,
      nodes: para.children,
      chrome: quoteChrome,
      mayReceiveFloats: effectiveContext.mayReceiveFloats,
      controller: effectiveContext.controller,
      environment: effectiveContext.environment,
      resolveHtml: effectiveContext.resolveHtml,
      lowercaseAuthorIds: effectiveContext.lowercaseAuthorIds,
      softBreakAsHardBreak: effectiveContext.softBreakAsHardBreak,
      run: (
        baseStyle: quoteTheme.bodyTextStyle(),
        theme: quoteTheme,
        delegates: effectiveContext.delegates,
        urlPolicy: effectiveContext.urlPolicy,
        textAlign: effectiveContext.textAlign,
        remoteImagesApproved: effectiveContext.remoteImagesApproved,
        onRequestLoadRemoteImages: effectiveContext.onRequestLoadRemoteImages,
        positionSpan: effectiveContext.inlinePositionSpan,
        selectionToken: _selectionTokenOf(node, effectiveContext),
        insideBlockLinkTarget: effectiveContext.enclosingBlockLink != null,
      ),
    );
    if (linelessQuote != null) {
      return linelessQuote;
    }
    if (canBuildFastSimpleInlines(para.children)) {
      final MarkdownRenderEnvironment env =
          effectiveContext.environment ??
          MarkdownRenderEnvironment.resolve(context);
      final TextStyle effectiveStyle = env.resolveTextStyle(
        quoteTheme.bodyTextStyle(),
      );
      final ({InlineSpan span, String plainText, Int32List? codeTabOffsets})
      built = buildFastSimpleInlineSpan(
        para.children,
        effectiveStyle,
        quoteTheme,
        softBreakAsHardBreak: effectiveContext.softBreakAsHardBreak,
      );
      return FastMarkdownText(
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
        chrome: quoteChrome,
        selectionToken: _selectionTokenOf(node, effectiveContext),
        tables: built.codeTabOffsets == null
            ? InlineRunTables.empty
            : InlineRunTables(codeTabOffsets: built.codeTabOffsets),
      );
    }
  }
  final MarkdownBlockRenderContext quoteContext = effectiveContext.copyWith(
    theme: quoteTheme,
  );
  final MarkdownOptions? columnOptions = quoteContext.documentOptions;
  final List<MarkdownBlockNode> children = node.children;
  final VisibleBlocks visible = VisibleBlocks(
    children,
    showFrontmatter: false,
    fallbackOptions: columnOptions,
  );
  final ({double top, double bottom}) vertical = blockquoteVerticalPadding(
    node,
    bm,
    showFrontmatter: false,
    fallbackOptions: columnOptions,
    visible: visible,
  );
  final ({double fixed, double yieldable})? ownInsets =
      effectiveContext.nestedInsetMemo == null
      ? null
      : containerHorizontalInsets(
          node,
          theme,
          theme.fontSize,
          TextScaler.noScaling,
        );
  final MarkdownFlowYieldSpec? yieldSpec = ownInsets == null
      ? null
      : _yieldSpecFor(
          node,
          effectiveContext,
          ownFixed: ownInsets.fixed,
          decisionFixed: ownInsets.fixed,
          decisionYieldable: ownInsets.yieldable,
        );
  final Widget container = MarkdownFlowPadding(
    expandWidth: true,
    padding: _blockQuoteContainerPadding(
      bm,
      top: vertical.top,
      bottom: vertical.bottom,
    ),
    decoration: BoxDecoration(
      color: theme.effectiveBlockquoteBackground,
      border: BorderDirectional(
        start: themeBorderSide(
          theme.effectiveBlockquoteBorder,
          bm.blockquoteBorderWidth,
        ),
      ),
    ),
    yieldSpec: yieldSpec,
    child: _buildBlockColumn(
      context,
      children,
      quoteContext,
      visibleBlocks: visible,
    ),
  );
  if (ownInsets == null) {
    return container;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: ownInsets.fixed,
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
      ownInset: containerHorizontalInsets(
        node,
        theme,
        theme.fontSize,
        TextScaler.noScaling,
        alertYields: false,
      ).fixed,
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

  final ({double fixed, double yieldable})? ownInsets =
      effectiveContext.nestedInsetMemo == null
      ? null
      : containerHorizontalInsets(
          node,
          theme,
          theme.fontSize,
          TextScaler.noScaling,
        );
  final MarkdownFlowYieldSpec? yieldSpec = ownInsets == null
      ? null
      : _yieldSpecFor(
          node,
          effectiveContext,
          ownFixed: ownInsets.fixed,
          decisionFixed: ownInsets.fixed,
          decisionYieldable: ownInsets.yieldable,
        );

  final Widget alertWidget = Semantics(
    container: true,
    label: '${node.title} alert',
    child: MarkdownFlowPadding(
      expandWidth: true,
      padding: _alertContainerPadding(bm),
      decoration: BoxDecoration(
        color: colors.background,
        // Omit borderRadius at 0 so BorderDirectional.paint does not assert
        // borderRadius == null for a non-uniform start-only border.
        borderRadius: bm.alertBorderRadius == 8.0
            ? _defaultAlertBorderRadius
            : bm.alertBorderRadius <= 0.0
            ? null
            : BorderRadiusDirectional.only(
                topEnd: Radius.circular(bm.alertBorderRadius),
                bottomEnd: Radius.circular(bm.alertBorderRadius),
              ),
        border: BorderDirectional(
          start: themeBorderSide(colors.border, bm.alertBorderWidth),
        ),
      ),
      yieldSpec: yieldSpec,
      child: FirstChildBaselineColumn(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        mayReceiveFloats: effectiveContext.mayReceiveFloats,
        children: <Widget>[
          // The title is a text leaf: selectable and painted by find, at its
          // place in the alert's rendered text by leaf order. The alert's
          // Semantics label names it, so it is read from there alone.
          ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SelectionContainer.disabled(
                  child: MarkdownSuppressBaseline(child: iconBadge),
                ),
                bm.alertHeaderGap == 8.0
                    ? const SizedBox(width: 8.0)
                    : SizedBox(width: bm.alertHeaderGap),
                buildFastOrRichInlineText(
                  context,
                  nodes: <MarkdownInlineNode>[TextNode(node.title)],
                  baseStyle: TextStyle(
                    color: colors.foreground,
                    fontSize: theme.fontSize * bm.alertTitleFontScale,
                    fontWeight: alertTitleFontWeight,
                    fontFamily: theme.fontFamily,
                  ),
                  theme: theme,
                  delegates: effectiveContext.delegates,
                  urlPolicy: effectiveContext.urlPolicy,
                  environment: effectiveContext.environment,
                  selectionToken: _selectionTokenOf(node, effectiveContext),
                ),
              ],
            ),
          ),
          if (node.children.isNotEmpty) ...<Widget>[
            if (VisibleBlocks(
              node.children,
              showFrontmatter: false,
              fallbackOptions: effectiveContext.documentOptions,
            ).anyVisible())
              bm.alertBodySpacing == 8.0
                  ? const SizedBox(height: 8.0)
                  : SizedBox(height: bm.alertBodySpacing),
            _buildBlockColumn(context, node.children, effectiveContext),
          ],
        ],
      ),
    ),
  );
  if (ownInsets == null) {
    return alertWidget;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: ownInsets.fixed,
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

double _listItemGap(ListNode node, MarkdownListMetrics lm) =>
    node.tight ? lm.tightItemSpacing : lm.looseItemSpacing;

Widget _buildList(
  BuildContext context,
  ListNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final List<ListItemNode> items = node.items;
  if (items.isEmpty) {
    if (node.omittedItemCount <= 0) {
      return const SizedBox.shrink();
    }
    return _listItemsNotice(context, node, renderContext, spaceAbove: false);
  }
  final MarkdownRenderEnvironment env =
      renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownListMetrics lm = theme.listMetrics;
  final MarkdownBlockRenderContext childContext = renderContext.copyWith(
    listDepth: renderContext.listDepth + 1,
  );
  final TextStyle markerStyle = _listMarkerStyle(env, theme);
  final double orderedWidth = _listOrderedMarkerWidth(node, lm, env, theme);
  final SizedBox markerGapBox = _listMarkerGapBox(lm, theme);
  final MarkdownBulletShape? sharedShape = node.ordered
      ? null
      : bulletShapeForDepth(renderContext.listDepth);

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
    sharedShape,
    env,
  );
  final bool isStream = renderContext.streamActiveListenable != null;
  final bool singleItemStartsBranch =
      items.length == 1 && _itemStartsBranch(items[0], renderContext);
  // A list of two or more items, or a one-item list whose item starts a
  // branch, wraps items in a column and keys each item by its branch identity
  // so edits across one and two items or streamed freezes keep the branch.
  final bool keyed = items.length > 1 || singleItemStartsBranch;
  Widget item(int i) {
    final bool itemTight = node.isItemTight(i);
    final String itemId = listItemBranchId(node, i, isStream: isStream);
    final Key? itemKey = keyed ? ValueKey<String>(itemId) : null;
    return _buildNestedBlock(
      renderContext,
      items[i],
      (listFacts, itemTight, node.ordered ? i : -1),
      reuseId: itemId,
      () => _wrapNestedBlockScope(
        renderContext,
        items[i],
        key: itemKey,
        _buildListItemBranch(
          context,
          items[i],
          renderContext,
          ordered: node.ordered,
          orderedWidth: orderedWidth,
          env: env,
          key: itemKey,
          build:
              (
                BuildContext context,
                MarkdownBlockRenderContext itemContext,
                Key? itemKey,
              ) => _buildListItem(
                context,
                items[i],
                itemContext,
                ordered: node.ordered,
                index: i,
                start: node.start,
                delimiter: node.delimiter,
                tight: itemTight,
                childContextOverride: identical(itemContext, renderContext)
                    ? childContext
                    : itemContext.copyWith(listDepth: childContext.listDepth),
                envOverride: env,
                markerStyleOverride: markerStyle,
                orderedMarkerWidth: orderedWidth,
                markerGapBoxOverride: markerGapBox,
                sharedShape: sharedShape,
                key: itemKey,
              ),
        ),
      ),
    );
  }

  final Widget listWidget;
  if (items.length == 1 && !singleItemStartsBranch) {
    listWidget = item(0);
  } else if (listUsesScalarItemGap(
    node,
    fallbackOptions: renderContext.documentOptions,
  )) {
    final double itemGap = _listItemGap(node, lm);
    listWidget = FirstChildBaselineColumn(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: itemGap,
      mayReceiveFloats: renderContext.mayReceiveFloats,
      children: <Widget>[for (int i = 0; i < items.length; i++) item(i)],
    );
  } else {
    final List<Widget> listChildren = <Widget>[];
    for (int i = 0; i < items.length; i++) {
      listChildren.add(item(i));
      if (i < items.length - 1) {
        final double gap = listItemGapAfter(
          node,
          i,
          theme,
          fallbackOptions: renderContext.documentOptions,
        );
        if (gap > 0.0) {
          listChildren.add(SizedBox(height: gap));
        }
      }
    }
    listWidget = FirstChildBaselineColumn(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      mayReceiveFloats: renderContext.mayReceiveFloats,
      children: listChildren,
    );
  }
  final Widget listContent = node.omittedItemCount <= 0
      ? listWidget
      : FirstChildBaselineColumn(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          mayReceiveFloats: renderContext.mayReceiveFloats,
          children: <Widget>[
            listWidget,
            _listItemsNotice(
              context,
              node,
              renderContext,
              env: env,
              markerStyle: markerStyle,
              orderedWidth: orderedWidth,
              markerGap: markerGapBox.width,
            ),
          ],
        );
  if (renderContext.nestedInsetMemo == null) {
    return listContent;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    renderContext,
    ownInset: containerHorizontalInsets(
      node,
      theme,
      theme.fontSize,
      env.textScaler,
    ).fixed,
    env: env,
    child: listContent,
  );
}

/// The notice for the items [node] left out, inset from the start edge to
/// where its items' content starts: the marker column [_buildListItem]
/// reserves (an ordered number or a bullet) and the gap after it.
///
/// Only an HTML list leaves items out, and an HTML list item carries no task
/// state, so no notice follows a task checkbox column.
///
/// [env], [markerStyle], [orderedWidth] and [markerGap] are the values the
/// list's items are built with; each is resolved here when omitted, as for a
/// list with no items.
Widget _listItemsNotice(
  BuildContext context,
  ListNode node,
  MarkdownBlockRenderContext renderContext, {
  bool spaceAbove = true,
  MarkdownRenderEnvironment? env,
  TextStyle? markerStyle,
  double? orderedWidth,
  double? markerGap,
}) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownListMetrics lm = theme.listMetrics;
  final MarkdownRenderEnvironment resolvedEnv =
      env ??
      renderContext.environment ??
      MarkdownRenderEnvironment.resolve(context);
  final double markerWidth;
  if (node.ordered) {
    markerWidth =
        orderedWidth ?? _listOrderedMarkerWidth(node, lm, resolvedEnv, theme);
  } else {
    final TextStyle style = markerStyle ?? _listMarkerStyle(resolvedEnv, theme);
    markerWidth = lm.effectiveUnorderedMarkerWidth(
      style.fontSize ?? kDefaultFontSize,
    );
  }
  final double inset =
      markerWidth + (markerGap ?? _listMarkerGapBox(lm, theme).width!);
  return Padding(
    padding: EdgeInsetsDirectional.only(start: inset),
    child: buildOmissionNotice(
      context,
      MarkdownOmission(
        kind: MarkdownOmissionKind.htmlListItems,
        count: node.omittedItemCount,
      ),
      renderContext,
      spaceAbove: spaceAbove,
    ),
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
  MarkdownBulletShape? sharedShape,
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
    final double bodyBaseline = measureBodyAlphabeticBaseline(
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
                  border: themeBorderAll(
                    checked ? theme.accent : theme.muted,
                    borderWidth,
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
    final MarkdownBulletShape shape =
        sharedShape ?? bulletShapeForDepth(renderContext.listDepth);
    final TextStyle markerStyle =
        markerStyleOverride ??
        env.resolveTextStyle(theme.bodyTextStyle(color: theme.muted));
    marker = MarkdownListBullet(
      shape: shape,
      geometry: BulletGeometry.of(shape, lm, markerStyle, env),
      color: theme.muted,
    );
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
    mayReceiveFloats: renderContext.mayReceiveFloats,
    children: <Widget>[
      marker,
      gapBox,
      Expanded(
        child: _buildBlockColumn(
          context,
          item.children,
          childContext,
          inListItemTight: tight,
        ),
      ),
    ],
  );
}

List<String> _leadingEmptyAnchorSlugs(List<MarkdownInlineNode> inlines) {
  List<String>? slugs;
  for (int i = 0; i < inlines.length; i++) {
    final MarkdownInlineNode inline = inlines[i];
    if (inline is! AnchorInlineNode || inline.children.isNotEmpty) {
      break;
    }
    final List<String> nodeSlugs = anchorInlineNodeSlugs(inline);
    if (nodeSlugs.isNotEmpty) {
      (slugs ??= <String>[]).addAll(nodeSlugs);
    }
  }
  return slugs ?? const <String>[];
}

MarkdownRenderEnvironment _environmentMergingStyle(
  MarkdownRenderEnvironment env,
  TextStyle style,
) {
  return MarkdownRenderEnvironment(
    textScaler: env.textScaler,
    textDirection: env.textDirection,
    selectionRegistrar: env.selectionRegistrar,
    selectionColor: env.selectionColor,
    selectionMouseCursor: env.selectionMouseCursor,
    locale: env.locale,
    hasOverlay: env.hasOverlay,
    defaultTextStyle: env.defaultTextStyle.merge(style),
    boldText: env.boldText,
    lineHeightScaleFactor: env.lineHeightScaleFactor,
    letterSpacing: env.letterSpacing,
    wordSpacing: env.wordSpacing,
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
  final List<List<MarkdownBlockNode>> captions = node.captions;
  final bool hasRowspan = tableHasRowspan(node);
  final HtmlTableGrid<TableCellNode>? grid = hasRowspan
      ? htmlTableGrid(node)
      : null;
  final int columnCount = grid != null
      ? grid.columnCount
      : tableColumnCount(node);
  final MarkdownTableMetrics tm = theme.tableMetrics;
  final MarkdownRenderEnvironment? env = renderContext.environment;
  final TextDirection resolvedDirection =
      env?.textDirection ??
      Directionality.maybeOf(context) ??
      TextDirection.ltr;

  List<MarkdownTableCaption>? captionItems;
  if (captions.isNotEmpty) {
    final MarkdownThemeData captionTheme = markdownContainerTheme(
      theme,
      foreground: theme.muted,
      fontSize: theme.fontSize * tm.captionFontScale,
    );
    final MarkdownBlockRenderContext captionContext = renderContext.copyWith(
      theme: captionTheme,
      textAlign: TextAlign.center,
    );
    final List<bool> captionDraws = List<bool>.filled(captions.length, false);
    int lastDrawingCaption = -1;
    for (int i = 0; i < captions.length; i++) {
      final List<MarkdownBlockNode> cap = captions[i];
      final bool draws = cap.length == 1 && cap.first is ParagraphNode
          ? inlinesDrawLine(
              (cap.first as ParagraphNode).children,
              resolveHtml: renderContext.resolveHtml,
              softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
            )
          : VisibleBlocks(
              cap,
              showFrontmatter: false,
              fallbackOptions: renderContext.documentOptions,
            ).anyVisible(0, cap.length);
      captionDraws[i] = draws;
      if (draws) {
        lastDrawingCaption = i;
      }
    }
    captionItems = <MarkdownTableCaption>[
      for (int i = 0; i < captions.length; i++)
        MarkdownTableCaption(
          drawsLine: captionDraws[i],
          bottomSpacing:
              captionDraws[i] && (columnCount > 0 || i < lastDrawingCaption)
              ? tm.captionBottomSpacing
              : 0.0,
          child: _buildBlockColumn(
            context,
            captions[i],
            captionContext,
            spacing: theme.blockSpacing,
            crossAxisAlignment: CrossAxisAlignment.center,
          ),
        ),
    ];
  }

  if (columnCount == 0) {
    final Widget? captionBox = captionItems == null
        ? null
        : tableOverflowBox(
            textDirection: resolvedDirection,
            theme: theme,
            showScrollbar: renderContext.renderOptions.horizontalScrollbar,
            focusBorderRadius: tm.borderRadius,
            child: MarkdownTableUnit(captions: captionItems),
          );
    return _withTableNotices(
      context,
      node,
      renderContext,
      captionBox,
      unitDraws:
          captionItems != null &&
          captionItems.any((MarkdownTableCaption c) => c.drawsLine),
    );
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

  final EdgeInsets cellPadding =
      tm.cellPaddingHorizontal == 12.0 && tm.cellPaddingVertical == 8.0
      ? _defaultTableCellPadding
      : EdgeInsets.symmetric(
          horizontal: tm.cellPaddingHorizontal,
          vertical: tm.cellPaddingVertical,
        );
  final double minColW = tm.minColumnWidth;
  final double? fastMinW = minColW > cellPadding.horizontal ? minColW : null;
  final int? headingLevel = renderContext.inheritedHeadingLevel;
  final TextStyle baseBody = headingLevel != null
      ? theme.headingTextStyle(headingLevel)
      : theme.bodyTextStyle();
  final TextStyle headerStyle = headingLevel != null
      ? baseBody
      : baseBody.copyWith(fontWeight: tableHeaderFontWeight);
  final TextStyle bodyStyle = headingLevel != null
      ? baseBody
      : baseBody.copyWith(fontWeight: bodyRunFontWeight);
  final TextStyle? resolvedHeaderStyle = env?.resolveTextStyle(headerStyle);
  final TextStyle? resolvedBodyStyle = env?.resolveTextStyle(bodyStyle);
  MarkdownRenderEnvironment? headerEnv;
  MarkdownRenderEnvironment resolveHeaderEnv() {
    if (headerEnv != null) {
      return headerEnv!;
    }
    final MarkdownRenderEnvironment base =
        env ?? MarkdownRenderEnvironment.resolve(context);
    return headerEnv = _environmentMergingStyle(base, headerStyle);
  }

  final MarkdownOptions? cellOptions = renderContext.documentOptions;

  // A table cell contains its floats: a cell whose own content holds a float
  // lays it out as a flow of its own (`MarkdownFlowRoot`) and its blocks are
  // built to receive floats; any other cell receives none, whatever reaches
  // the table, and keeps its subtree.
  Widget buildCell(
    TableCellNode cell,
    int col, {
    required bool isHeader,
    int span = 1,
  }) {
    final bool holdsFloats =
        cellOptions != null &&
        tableCellFloatCountOf(cell, fallbackOptions: cellOptions) > 0;
    final TableAlignment alignment = resolveAlignment(cell, col);
    final TextAlign textAlign = _textAlignForTableAlignment(alignment);
    final double? effFastMinW = span == 1
        ? fastMinW
        : (minColW * span > cellPadding.horizontal ? minColW * span : null);
    final BoxConstraints effRichConstraints = span == 1 && minColW == 24.0
        ? _defaultTableRichCellConstraints
        : BoxConstraints(minWidth: minColW * span);
    final List<MarkdownBlockNode> cellBlocks = cell.blocks;
    if (cellBlocks.isNotEmpty) {
      final AlignmentGeometry boxAlign = _boxAlignmentForTableAlignment(
        alignment,
      );
      final TextDirection? physicalDirection =
          alignment == TableAlignment.left || alignment == TableAlignment.right
          ? TextDirection.ltr
          : null;
      final MarkdownBlockRenderContext cellContext;
      if (isHeader) {
        final MarkdownRenderEnvironment hEnv = resolveHeaderEnv();
        cellContext = renderContext.copyWith(
          textAlign: textAlign,
          resolvedBodyStyle:
              resolvedHeaderStyle ?? hEnv.resolveTextStyle(headerStyle),
          environment: hEnv,
          mayReceiveFloats: holdsFloats,
        );
      } else {
        cellContext = renderContext.copyWith(
          textAlign: textAlign,
          mayReceiveFloats: holdsFloats,
        );
      }
      Widget blockColumn = _buildBlockColumn(
        context,
        cellBlocks,
        cellContext,
        spacing: theme.blockSpacing,
        crossAxisAlignment: _crossAxisForTextAlign(textAlign),
        textDirection: physicalDirection,
      );
      if (isHeader) {
        blockColumn = DefaultTextStyle.merge(
          style: headerStyle,
          child: blockColumn,
        );
      }
      final Widget cellWidget = ConstrainedBox(
        constraints: effRichConstraints,
        child: Padding(
          padding: cellPadding,
          child: Align(
            alignment: boxAlign,
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: holdsFloats
                ? MarkdownFlowRoot(child: blockColumn)
                : blockColumn,
          ),
        ),
      );
      if (renderContext.controller != null) {
        final List<String> anchorSlugs = _leadingEmptyAnchorSlugs(
          cell.children,
        );
        if (anchorSlugs.isNotEmpty) {
          return MarkdownAnchorTarget(
            slugs: anchorSlugs,
            controller: renderContext.controller,
            child: cellWidget,
          );
        }
      }
      return cellWidget;
    }
    if (canBuildFastSimpleInlines(cell.children)) {
      return buildFastOrRichInlineText(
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
        chrome: FastTextChrome(
          contentPadding: cellPadding,
          minWidth: effFastMinW,
        ),
        positionSpan: renderContext.inlinePositionSpan,
        resolveHtml: renderContext.resolveHtml,
        lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
        softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
        insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
        selectionToken: _selectionTokenOf(node, renderContext),
      );
    }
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
      lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
      softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
      insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
      selectionToken: _selectionTokenOf(node, renderContext),
      mayReceiveFloats: holdsFloats,
    );
    return ConstrainedBox(
      constraints: effRichConstraints,
      child: Padding(
        padding: cellPadding,
        child: Align(
          alignment: boxAlign,
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: holdsFloats ? MarkdownFlowRoot(child: textWidget) : textWidget,
        ),
      ),
    );
  }

  final List<MarkdownTableCell> tableCells = <MarkdownTableCell>[];
  int rowIndex = 0;

  if (grid == null) {
    void addRow(List<TableCellNode> rowCells, {required bool isHeaderRow}) {
      int nextCol = 0;
      forEachActiveTableCell(rowCells, (TableCellNode cell, int col, int span) {
        final bool isHeader = isHeaderRow || rawTableCellIsHtmlHeader(cell);
        tableCells.add(
          MarkdownTableCell(
            row: rowIndex,
            column: col,
            colspan: span,
            isHeader: isHeader,
            child: buildCell(cell, col, isHeader: isHeader, span: span),
          ),
        );
        nextCol = col + span;
      }, maxColumns: columnCount);
      while (nextCol < columnCount) {
        final TableAlignment fallbackAlign = nextCol < alignments.length
            ? alignments[nextCol]
            : TableAlignment.none;
        tableCells.add(
          MarkdownTableCell(
            row: rowIndex,
            column: nextCol,
            colspan: 1,
            isHeader: isHeaderRow,
            child: buildCell(
              TableCellNode(alignment: fallbackAlign),
              nextCol,
              isHeader: isHeaderRow,
              span: 1,
            ),
          ),
        );
        nextCol++;
      }
      rowIndex++;
    }

    if (headers.isNotEmpty) {
      addRow(headers, isHeaderRow: true);
    }
    for (int r = 0; r < rows.length; r++) {
      addRow(rows[r], isHeaderRow: false);
    }
  } else {
    rowIndex = grid.rowCount;
    final List<int> coveredUntilRow = List<int>.filled(columnCount, 0);
    for (int r = 0; r < grid.rowCount; r++) {
      final bool isHeaderRow = headers.isNotEmpty && r == 0;
      int nextCol = 0;
      final List<HtmlTablePlacedCell<TableCellNode>> placedRow = grid.rows[r];
      for (int i = 0; i < placedRow.length; i++) {
        final HtmlTablePlacedCell<TableCellNode> placed = placedRow[i];
        nextCol = placed.col;
        final int endCol = math.min(columnCount, placed.col + placed.colspan);
        final int coverEndRow = r + placed.rowspan;
        for (int c = placed.col; c < endCol; c++) {
          if (coverEndRow > coveredUntilRow[c]) {
            coveredUntilRow[c] = coverEndRow;
          }
        }
        final bool isHeader =
            isHeaderRow || rawTableCellIsHtmlHeader(placed.cell);
        tableCells.add(
          MarkdownTableCell(
            row: r,
            column: placed.col,
            colspan: placed.colspan,
            rowspan: placed.rowspan,
            isHeader: isHeader,
            child: buildCell(
              placed.cell,
              placed.col,
              isHeader: isHeader,
              span: placed.colspan,
            ),
          ),
        );
        nextCol = endCol;
      }
      while (nextCol < columnCount) {
        if (coveredUntilRow[nextCol] <= r) {
          final TableAlignment fallbackAlign = nextCol < alignments.length
              ? alignments[nextCol]
              : TableAlignment.none;
          tableCells.add(
            MarkdownTableCell(
              row: r,
              column: nextCol,
              colspan: 1,
              rowspan: 1,
              isHeader: isHeaderRow,
              child: buildCell(
                TableCellNode(alignment: fallbackAlign),
                nextCol,
                isHeader: isHeaderRow,
                span: 1,
              ),
            ),
          );
        }
        nextCol++;
      }
    }
  }

  final Widget tableWidget = MarkdownTable(
    columnCount: columnCount,
    rowCount: rowIndex,
    hasHeaderRow: headers.isNotEmpty,
    textDirection: resolvedDirection,
    minColumnWidth: minColW,
    borderColor: theme.effectiveTableBorder,
    borderWidth: tm.borderWidth,
    borderRadius: tm.borderRadius,
    headerBackground: theme.effectiveTableHeaderBackground,
    stripeBackground: theme.effectiveTableStripeBackground,
    cells: tableCells,
  );

  final Widget unitWidget = captionItems == null
      ? tableWidget
      : MarkdownTableUnit(captions: captionItems, table: tableWidget);

  final Widget overflowBox = tableOverflowBox(
    textDirection: resolvedDirection,
    theme: theme,
    showScrollbar: renderContext.renderOptions.horizontalScrollbar,
    focusBorderRadius: tm.borderRadius,
    child: unitWidget,
  );

  return _withTableNotices(
    context,
    node,
    renderContext,
    overflowBox,
    unitDraws: true,
  );
}

/// Returns [unit], the table's drawn unit (or `null` when the table draws no
/// unit), followed by the notices of the rows and then the columns the table
/// left out, each below and outside the unit's horizontal scroll.
///
/// The notices are drawn from [TableNode.omittedRowCount] and
/// [TableNode.omittedColumnCount]; the rest of an HTML run that a table may
/// also report is drawn by the block dispatch. When [unitDraws] is `false`
/// nothing is drawn above the first notice, so it takes no space above.
///
/// The unit keeps the place it takes with no notice; each notice sits at the
/// start edge.
Widget _withTableNotices(
  BuildContext context,
  TableNode node,
  MarkdownBlockRenderContext renderContext,
  Widget? unit, {
  required bool unitDraws,
}) {
  final int rows = node.omittedRowCount;
  final int columns = node.omittedColumnCount;
  if (rows <= 0 && columns <= 0) {
    return unit ?? const SizedBox.shrink();
  }
  bool drawnAbove = unitDraws;
  final List<Widget> children = <Widget>[?unit];
  for (final MarkdownOmission omission in <MarkdownOmission>[
    if (rows > 0)
      MarkdownOmission(kind: MarkdownOmissionKind.htmlTableRows, count: rows),
    if (columns > 0)
      MarkdownOmission(
        kind: MarkdownOmissionKind.htmlTableColumns,
        count: columns,
      ),
  ]) {
    children.add(
      buildOmissionNotice(
        context,
        omission,
        renderContext,
        spaceAbove: drawnAbove,
      ),
    );
    drawnAbove = true;
  }
  if (unit == null) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
  return _UnitWithNotices(
    textAlign: renderContext.textAlign,
    children: children,
  );
}

/// Lays out a table unit (the first child) with the notices below it, so
/// the unit lands where the block column would put it alone.
///
/// The unit receives the width constraints this widget receives: under a
/// tight width it fills that width as it does alone. Under a loose width it
/// sits at [textAlign]'s side, the side an aligned block column places it
/// on. Each notice sits at the start edge.
final class _UnitWithNotices extends MultiChildRenderObjectWidget {
  const _UnitWithNotices({required this.textAlign, required super.children});

  final TextAlign textAlign;

  @override
  _RenderUnitWithNotices createRenderObject(BuildContext context) =>
      _RenderUnitWithNotices(textAlign, Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderUnitWithNotices renderObject,
  ) {
    renderObject
      ..textAlign = textAlign
      ..textDirection = Directionality.of(context);
  }
}

final class _UnitWithNoticesParentData
    extends ContainerBoxParentData<RenderBox> {}

final class _RenderUnitWithNotices extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _UnitWithNoticesParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _UnitWithNoticesParentData> {
  _RenderUnitWithNotices(this._textAlign, this._textDirection);

  TextAlign get textAlign => _textAlign;
  TextAlign _textAlign;
  set textAlign(TextAlign value) {
    if (_textAlign == value) {
      return;
    }
    _textAlign = value;
    markNeedsLayout();
  }

  TextDirection get textDirection => _textDirection;
  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) {
      return;
    }
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _UnitWithNoticesParentData) {
      child.parentData = _UnitWithNoticesParentData();
    }
  }

  /// The share of the free width that goes before the unit.
  double get _unitFreeShare {
    final bool rtl = _textDirection == TextDirection.rtl;
    switch (_textAlign) {
      case TextAlign.left:
        return 0.0;
      case TextAlign.right:
        return 1.0;
      case TextAlign.center:
        return 0.5;
      case TextAlign.start:
      case TextAlign.justify:
        return rtl ? 1.0 : 0.0;
      case TextAlign.end:
        return rtl ? 0.0 : 1.0;
    }
  }

  static BoxConstraints _unitConstraints(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: constraints.minWidth,
        maxWidth: constraints.maxWidth,
      );

  static BoxConstraints _noticeConstraints(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: constraints.maxWidth);

  Size _computeSize(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints constraints) sizeOf,
  ) {
    double width = 0.0;
    double height = 0.0;
    RenderBox? child = firstChild;
    bool isUnit = true;
    while (child != null) {
      final Size size = sizeOf(
        child,
        isUnit
            ? _unitConstraints(constraints)
            : _noticeConstraints(constraints),
      );
      width = math.max(width, size.width);
      height += size.height;
      isUnit = false;
      child = childAfter(child);
    }
    return constraints.constrain(Size(width, height));
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    double width = 0.0;
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      width = math.max(width, c.getMinIntrinsicWidth(double.infinity));
    }
    return width;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    double width = 0.0;
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      width = math.max(width, c.getMaxIntrinsicWidth(double.infinity));
    }
    return width;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    double height = 0.0;
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      height += c.getMinIntrinsicHeight(width);
    }
    return height;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    double height = 0.0;
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      height += c.getMaxIntrinsicHeight(width);
    }
    return height;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _computeSize(
    constraints,
    (RenderBox child, BoxConstraints c) => child.getDryLayout(c),
  );

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => firstChild?.getDryBaseline(_unitConstraints(constraints), baseline);

  @override
  void performLayout() {
    size = _computeSize(constraints, (RenderBox child, BoxConstraints c) {
      child.layout(c, parentUsesSize: true);
      return child.size;
    });
    final bool rtl = _textDirection == TextDirection.rtl;
    double y = 0.0;
    RenderBox? child = firstChild;
    bool isUnit = true;
    while (child != null) {
      final double free = math.max(0.0, size.width - child.size.width);
      final double share = isUnit ? _unitFreeShare : (rtl ? 1.0 : 0.0);
      (child.parentData! as _UnitWithNoticesParentData).offset = Offset(
        free * share,
        y,
      );
      y += child.size.height;
      isUnit = false;
      child = childAfter(child);
    }
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

/// Builds the notice for [omission], drawn after the content of the block
/// that reports it.
///
/// The one owner of a notice's look. The default draws [MarkdownOmission.notice]
/// in the theme's muted colour at the table caption scale, laid out left to
/// right because its words are English, and aligned to the start edge of the
/// block's direction. It is announced as [MarkdownOmission.description],
/// without the ellipsis, holds no link and takes no focus. When the delegates
/// set [MarkdownBuilderDelegates.omissionBuilder], that builder's widget is
/// drawn in place of the default.
///
/// Either way the notice registers no selectable and is not findable, so a
/// drag selection, its copy and find pass over it. With [spaceAbove] the
/// notice keeps the theme's `blockSpacing` above it; the first notice of a
/// block that draws nothing above it passes `false`. A notice is never a
/// block: block gaps and block visibility never see it.
Widget buildOmissionNotice(
  BuildContext context,
  MarkdownOmission omission,
  MarkdownBlockRenderContext renderContext, {
  bool spaceAbove = true,
}) {
  final MarkdownThemeData theme = renderContext.theme;
  final MarkdownOmissionBuilder? hostBuilder =
      renderContext.delegates.omissionBuilder;
  final Widget content;
  if (hostBuilder != null) {
    content = hostBuilder(context, omission);
  } else {
    final MarkdownRenderEnvironment? env = renderContext.environment;
    final TextDirection blockDirection =
        env?.textDirection ??
        Directionality.maybeOf(context) ??
        TextDirection.ltr;
    final String text = omission.notice;
    final TextStyle style = theme
        .bodyTextStyle(color: theme.muted)
        .copyWith(
          fontSize: theme.fontSize * theme.tableMetrics.captionFontScale,
        );
    final TextStyle effectiveStyle =
        env?.resolveTextStyle(style) ??
        DefaultTextStyle.of(context).style.merge(style);
    content = Semantics(
      container: true,
      label: omission.description,
      child: ExcludeSemantics(
        child: Align(
          alignment: AlignmentDirectional.centerStart.resolve(blockDirection),
          child: FastMarkdownText(
            span: TextSpan(text: text, style: effectiveStyle),
            plainText: text,
            effectiveStyle: effectiveStyle,
            resolvedTextAlign: TextAlign.left,
            resolvedTextDirection: TextDirection.ltr,
            resolvedTextScaler:
                env?.textScaler ?? MediaQuery.textScalerOf(context),
            resolvedLocale: env?.locale ?? Localizations.maybeLocaleOf(context),
            selectionRegistrar: null,
            findable: false,
          ),
        ),
      ),
    );
  }
  final Widget notice = SelectionContainer.disabled(child: content);
  if (!spaceAbove) {
    return notice;
  }
  return Padding(
    padding: EdgeInsets.only(top: theme.blockSpacing),
    child: notice,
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
  /// Open state used only when neither a [MarkdownController] nor the branch
  /// around the block owns it.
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
    final bool viewIdChanged =
        _nestedBlockViewId(oldWidget.node, oldWidget.renderContext) !=
        _nestedBlockViewId(widget.node, widget.renderContext);
    if (controller == null &&
        (viewIdChanged ||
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

  /// The owner of the open states of the branch around the block.
  DetailsDisclosures? get _disclosures =>
      widget.renderContext.detailsDisclosures ??
      widget.renderContext.nestedInsetMemo?.disclosures;

  bool get _isOpen {
    final DetailsDisclosures? disclosures = _disclosures;
    if (disclosures != null) {
      return disclosures.isOpen(widget.node);
    }
    final MarkdownController? controller = widget.renderContext.controller;
    return controller != null
        ? resolveControllerDetailsNodeOpen(controller, widget.node)
        : _uncontrolledIsOpen;
  }

  void _toggle() {
    final DetailsDisclosures? disclosures = _disclosures;
    if (disclosures != null) {
      disclosures.toggle(widget.node);
      return;
    }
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
    final MarkdownBlockRenderContext effectiveContext =
        _ensureNestedInsetContext(context, widget.node, widget.renderContext);
    final MarkdownThemeData theme = effectiveContext.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final bool isOpen = _isOpen;
    final TextDirection textDir =
        effectiveContext.environment?.textDirection ??
        Directionality.maybeOf(context) ??
        TextDirection.ltr;
    final ({double fixed, double yieldable})? ownInsets =
        effectiveContext.nestedInsetMemo == null
        ? null
        : containerHorizontalInsets(
            widget.node,
            theme,
            theme.fontSize,
            TextScaler.noScaling,
          );
    final MarkdownFlowYieldSpec? rowYieldSpec = ownInsets == null
        ? null
        : _yieldSpecFor(
            widget.node,
            effectiveContext,
            ownFixed: ownInsets.fixed,
            decisionFixed: chrome.detailsBodyPadding,
            decisionYieldable: chrome.detailsBodyPadding,
          );
    final ({
      List<MarkdownInlineNode> inlines,
      String? label,
      String semanticLabel,
    })
    summary = detailsSummaryOf(
      widget.node,
      resolveHtml: effectiveContext.resolveHtml,
    );
    final List<MarkdownInlineNode> summaryInlines = widget.node.summaryInlines;
    final List<MarkdownInlineNode> summaryNodes;
    if (summary.label == null) {
      summaryNodes = summaryInlines;
    } else if (summaryInlines.isEmpty) {
      summaryNodes = <MarkdownInlineNode>[TextNode(summary.label!)];
    } else {
      summaryNodes = <MarkdownInlineNode>[
        ...summaryInlines,
        TextNode(summary.label!),
      ];
    }

    final Widget card = MarkdownFlowPadding(
      expandWidth: true,
      padding: _detailsCardPadding(chrome),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
        border: themeBorderAll(theme.border, chrome.cardBorderWidth),
      ),
      child: FirstChildBaselineColumn(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        mayReceiveFloats: effectiveContext.mayReceiveFloats,
        children: <Widget>[
          MarkdownInteractiveAction(
            onActivate: _toggle,
            semanticLabel: summary.semanticLabel,
            expanded: isOpen,
            focusBorderColor: theme.accent,
            focusBorderWidth: chrome.focusBorderWidth,
            borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
            child: MarkdownFlowPadding(
              padding:
                  chrome.detailsSummaryPaddingHorizontal == 12.0 &&
                      chrome.detailsSummaryPaddingVertical == 10.0
                  ? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0)
                  : EdgeInsets.symmetric(
                      horizontal: chrome.detailsSummaryPaddingHorizontal,
                      vertical: chrome.detailsSummaryPaddingVertical,
                    ),
              yieldSpec: rowYieldSpec,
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
                      mayReceiveFloats: effectiveContext.mayReceiveFloats,
                      nodes: summaryNodes,
                      baseStyle: theme.bodyTextStyle().copyWith(
                        fontWeight: bodyRunFontWeight,
                      ),
                      theme: theme,
                      delegates: effectiveContext.delegates,
                      urlPolicy: effectiveContext.urlPolicy,
                      controller: effectiveContext.controller,
                      remoteImagesApproved:
                          effectiveContext.remoteImagesApproved,
                      onRequestLoadRemoteImages:
                          effectiveContext.onRequestLoadRemoteImages,
                      environment: effectiveContext.environment
                          ?.withSelectionMouseCursor(SystemMouseCursors.click),
                      positionSpan: effectiveContext.inlinePositionSpan,
                      resolveHtml: effectiveContext.resolveHtml,
                      lowercaseAuthorIds: effectiveContext.lowercaseAuthorIds,
                      softBreakAsHardBreak:
                          effectiveContext.softBreakAsHardBreak,
                      insideBlockLinkTarget:
                          effectiveContext.enclosingBlockLink != null,
                      selectionToken: _selectionTokenOf(
                        widget.node,
                        effectiveContext,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isOpen) ...<Widget>[
            MarkdownFlowRule(
              child: Container(
                height: _drawnBorderWidth(chrome.cardBorderWidth),
                color: theme.border,
              ),
            ),
            MarkdownFlowPadding(
              padding: _detailsBodyPadding(chrome),
              yieldSpec: rowYieldSpec,
              child: _buildBlockColumn(
                context,
                widget.node.children,
                effectiveContext,
              ),
            ),
          ],
        ],
      ),
    );
    if (ownInsets == null) {
      return card;
    }
    return _maybeWrapNestedContainerOverflow(
      context,
      widget.node,
      effectiveContext,
      ownInset: ownInsets.fixed,
      child: card,
    );
  }
}

/// How an aligned container lays its children out: the text alignment its
/// children take, the cross alignment of its column, and the direction that
/// column lays out in, `null` for the ambient one.
typedef MarkdownAlignedLayout = ({
  TextAlign textAlign,
  CrossAxisAlignment crossAxisAlignment,
  TextDirection? textDirection,
});

/// The layout of [node] inside a container whose text alignment is
/// [inherited]; one owner for the block builder and the rows of a split
/// container.
MarkdownAlignedLayout alignedBlockLayoutOf(
  AlignedBlockNode node,
  TextAlign inherited,
) {
  // A container with no alignment of its own (a `<div>` with no `align`, or
  // the wrapper of an element with only `dir`) keeps the alignment of the
  // container around it, as CSS `text-align` inherits.
  final TextAlign textAlign = node.alignment == TableAlignment.none
      ? inherited
      : _textAlignForTableAlignment(node.alignment);
  // A physical left or right lays the column out left to right, so its start
  // or end cross alignment means left or right under any ambient direction;
  // the outer column's direction does not reach the columns inside it.
  return (
    textAlign: textAlign,
    crossAxisAlignment: _crossAxisForTextAlign(textAlign),
    textDirection: textAlign == TextAlign.left || textAlign == TextAlign.right
        ? TextDirection.ltr
        : null,
  );
}

Widget _buildAlignedBlock(
  BuildContext context,
  AlignedBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  MarkdownRowSlice? slice,
}) {
  final MarkdownAlignedLayout layout = alignedBlockLayoutOf(
    node,
    renderContext.textAlign,
  );
  final MarkdownBlockRenderContext alignedContext = renderContext.copyWith(
    textAlign: layout.textAlign,
  );
  final Widget alignedWidget = MarkdownFlowPadding(
    padding: EdgeInsets.zero,
    expandWidth: true,
    child: _buildBlockColumn(
      context,
      node.children,
      alignedContext,
      crossAxisAlignment: layout.crossAxisAlignment,
      textDirection: layout.textDirection,
      isMarginTransparentContainer: true,
      slice: slice,
    ),
  );
  if ((slice == null || slice.opens) &&
      renderContext.resolveHtml &&
      renderContext.controller != null) {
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

/// What an aligned container or a resolved HTML block above a split row
/// gives the row: the alignment twin of its column (the text alignment its
/// children take, the column's cross alignment and direction, and the
/// environment the row is built under) and the gaps its column gives, so
/// each row sits where the whole column puts its blocks.
final class MarkdownContainerRowPlan implements MarkdownRowPlanLink {
  MarkdownContainerRowPlan._({
    required this.environment,
    required this.textAlign,
    required this.crossAxisAlignment,
    required this.textDirection,
    required this.gaps,
  });

  /// The plan of [container], reached with [renderContext], whose text
  /// alignment is the one [container] inherits.
  factory MarkdownContainerRowPlan.of(
    MarkdownBlockNode container,
    MarkdownBlockRenderContext renderContext,
  ) {
    TextAlign textAlign = renderContext.textAlign;
    CrossAxisAlignment cross = CrossAxisAlignment.stretch;
    TextDirection? direction;
    if (container is AlignedBlockNode) {
      final MarkdownAlignedLayout layout = alignedBlockLayoutOf(
        container,
        textAlign,
      );
      textAlign = layout.textAlign;
      cross = layout.crossAxisAlignment;
      direction = layout.textDirection;
    }
    return MarkdownContainerRowPlan._(
      environment: renderContext.environment,
      textAlign: textAlign,
      crossAxisAlignment: cross,
      textDirection: direction,
      gaps: _containerColumnGapsOf(
        container,
        renderContext,
        crossAxisAlignment: cross,
        textDirection: direction,
      ),
    );
  }

  /// Environment the rows are built under.
  final MarkdownRenderEnvironment? environment;

  /// Text alignment the container's children take.
  final TextAlign textAlign;

  /// Cross alignment of the container's column.
  final CrossAxisAlignment crossAxisAlignment;

  /// Direction the container's column lays out in, `null` for the ambient
  /// one.
  final TextDirection? textDirection;

  /// The gaps of the container's column.
  final MarkdownColumnGaps gaps;

  @override
  bool sameLayoutAs(MarkdownRowPlanLink other) =>
      other is MarkdownContainerRowPlan &&
      environment == other.environment &&
      textAlign == other.textAlign &&
      crossAxisAlignment == other.crossAxisAlignment &&
      textDirection == other.textDirection &&
      gaps.sameAs(other.gaps);
}

Widget _buildFigureBlock(
  BuildContext context,
  FigureBlockNode node,
  MarkdownBlockRenderContext renderContext,
) {
  final MarkdownBlockRenderContext effectiveContext = _ensureNestedInsetContext(
    context,
    node,
    renderContext,
  );
  final MarkdownThemeData theme = effectiveContext.theme;
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  final MarkdownBlockRenderContext figureContext = effectiveContext.copyWith(
    textAlign: TextAlign.center,
  );
  final ({double fixed, double yieldable})? ownInsets =
      effectiveContext.nestedInsetMemo == null
      ? null
      : containerHorizontalInsets(
          node,
          theme,
          theme.fontSize,
          TextScaler.noScaling,
        );
  final MarkdownFlowYieldSpec? yieldSpec = ownInsets == null
      ? null
      : _yieldSpecFor(
          node,
          effectiveContext,
          ownFixed: ownInsets.fixed,
          decisionFixed: ownInsets.fixed,
          decisionYieldable: ownInsets.yieldable,
        );
  final List<MarkdownInlineNode> captionNodes = node.captionInlines.isNotEmpty
      ? node.captionInlines
      : (node.caption != null && node.caption!.isNotEmpty
            ? <MarkdownInlineNode>[TextNode(node.caption!)]
            : const <MarkdownInlineNode>[]);
  final List<MarkdownBlockNode> children = node.children;
  final Widget card;
  if (captionNodes.isEmpty) {
    card = _buildFigureCard(
      chrome,
      theme,
      <Widget>[
        _buildBlockColumn(
          context,
          children,
          figureContext,
          crossAxisAlignment: CrossAxisAlignment.center,
        ),
      ],
      mayReceiveFloats: figureContext.mayReceiveFloats,
      yieldSpec: yieldSpec,
    );
  } else {
    // The parts draw in source order: the children before the caption, the
    // caption, the children after it. The walk visits the stored children; the
    // view builds the (possibly shifted) children at the same indices.
    int split = children.length;
    int visited = 0;
    forEachFigurePart(
      node,
      onChild: (MarkdownBlockNode _) => visited++,
      onCaption: () => split = visited,
    );
    final List<MarkdownBlockNode> before = split == children.length
        ? children
        : children.sublist(0, split);
    final List<MarkdownBlockNode> after = split == children.length
        ? const <MarkdownBlockNode>[]
        : children.sublist(split);
    final MarkdownOptions? fallbackOptions = effectiveContext.documentOptions;
    final bool beforeDraws =
        before.isNotEmpty &&
        VisibleBlocks(
          before,
          showFrontmatter: false,
          fallbackOptions: fallbackOptions,
        ).anyVisible();
    final bool afterDraws =
        after.isNotEmpty &&
        VisibleBlocks(
          after,
          showFrontmatter: false,
          fallbackOptions: fallbackOptions,
        ).anyVisible();
    final bool captionDraws = inlinesDrawLine(
      captionNodes,
      resolveHtml: effectiveContext.resolveHtml,
      softBreakAsHardBreak: effectiveContext.softBreakAsHardBreak,
    );
    final double bodyGapHeight =
        theme.blockSpacing * theme.blockMetrics.nestedBlockSpacingFactor;
    final Widget gap = chrome.figureCaptionTopSpacing == 8.0
        ? const SizedBox(height: 8.0)
        : SizedBox(height: chrome.figureCaptionTopSpacing);
    Widget column(List<MarkdownBlockNode> run) => _buildBlockColumn(
      context,
      run,
      figureContext,
      crossAxisAlignment: CrossAxisAlignment.center,
    );

    card = _buildFigureCard(
      chrome,
      theme,
      <Widget>[
        if (before.isNotEmpty) column(before),
        // The caption gap sits between a drawing caption and a drawing body run
        // beside it; a lineless caption between two drawing body runs keeps one
        // nested body gap between them while still mounting its anchors.
        if (captionDraws && beforeDraws)
          gap
        else if (!captionDraws &&
            beforeDraws &&
            afterDraws &&
            bodyGapHeight > 0.0)
          SizedBox(height: bodyGapHeight),
        buildFastOrRichInlineText(
          context,
          mayReceiveFloats: figureContext.mayReceiveFloats,
          nodes: captionNodes,
          baseStyle: theme
              .bodyTextStyle(color: theme.muted)
              .copyWith(
                fontSize: theme.fontSize * chrome.figureCaptionFontScale,
                fontStyle: FontStyle.italic,
              ),
          theme: theme,
          delegates: effectiveContext.delegates,
          urlPolicy: effectiveContext.urlPolicy,
          controller: effectiveContext.controller,
          textAlign: TextAlign.center,
          remoteImagesApproved: effectiveContext.remoteImagesApproved,
          onRequestLoadRemoteImages: effectiveContext.onRequestLoadRemoteImages,
          environment: effectiveContext.environment,
          positionSpan: effectiveContext.inlinePositionSpan,
          resolveHtml: effectiveContext.resolveHtml,
          lowercaseAuthorIds: effectiveContext.lowercaseAuthorIds,
          softBreakAsHardBreak: effectiveContext.softBreakAsHardBreak,
          insideBlockLinkTarget: effectiveContext.enclosingBlockLink != null,
          selectionToken: _selectionTokenOf(node, effectiveContext),
        ),
        if (captionDraws && afterDraws) gap,
        if (after.isNotEmpty) column(after),
      ],
      mayReceiveFloats: figureContext.mayReceiveFloats,
      yieldSpec: yieldSpec,
    );
  }
  if (ownInsets == null) {
    return card;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: ownInsets.fixed,
    child: card,
  );
}

/// The bordered card a figure draws its [parts] in, top to bottom.
Widget _buildFigureCard(
  MarkdownChromeMetrics chrome,
  MarkdownThemeData theme,
  List<Widget> parts, {
  required bool mayReceiveFloats,
  MarkdownFlowYieldSpec? yieldSpec,
}) {
  return MarkdownFlowPadding(
    expandWidth: true,
    padding: _figureCardPadding(chrome),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
      border: themeBorderAll(theme.border, chrome.cardBorderWidth),
    ),
    yieldSpec: yieldSpec,
    child: FirstChildBaselineColumn(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      mayReceiveFloats: mayReceiveFloats,
      children: parts,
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
  final bool insideBlockLink = renderContext.enclosingBlockLink != null;
  if (renderContext.delegates.enableBuiltInMath) {
    return buildBuiltInMathBlockWidget(
      context: context,
      node: node,
      theme: renderContext.theme,
      delegates: renderContext.delegates,
      urlPolicy: renderContext.urlPolicy,
      hasAncestorSelection:
          renderContext.environment?.selectionRegistrar != null,
      isInsideLinkTarget: insideBlockLink,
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
        border: themeBorderAll(theme.border, chrome.cardBorderWidth),
      ),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: MarkdownRichText(
            node.latex,
            style: theme.codeTextStyle().copyWith(
              color: insideBlockLink ? theme.effectiveLinkColor : null,
              fontStyle: FontStyle.italic,
            ),
            codeTabStops: true,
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
  final EdgeInsetsDirectional indentPadding = _definitionIndentPadding(bm);
  final EdgeInsetsDirectional contentPadding = _definitionContentPadding(bm);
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
      ownInset: containerHorizontalInsets(
        node,
        theme,
        theme.fontSize,
        TextScaler.noScaling,
      ).fixed,
      child: customDefList,
    );
  }

  final Widget listWidget = FirstChildBaselineColumn(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    mayReceiveFloats: effectiveContext.mayReceiveFloats,
    children: <Widget>[
      for (int g = 0; g < groups.length; g++)
        MarkdownFlowPadding(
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
    ownInset: containerHorizontalInsets(
      node,
      theme,
      theme.fontSize,
      TextScaler.noScaling,
    ).fixed,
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
  return FirstChildBaselineColumn(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    mayReceiveFloats: renderContext.mayReceiveFloats,
    children: <Widget>[
      buildFastOrRichInlineText(
        context,
        mayReceiveFloats: renderContext.mayReceiveFloats,
        nodes: group.term,
        baseStyle: theme.bodyTextStyle().copyWith(
          fontWeight: definitionTermFontWeight,
        ),
        theme: theme,
        delegates: renderContext.delegates,
        urlPolicy: renderContext.urlPolicy,
        controller: renderContext.controller,
        remoteImagesApproved: renderContext.remoteImagesApproved,
        onRequestLoadRemoteImages: renderContext.onRequestLoadRemoteImages,
        environment: renderContext.environment,
        positionSpan: renderContext.inlinePositionSpan,
        resolveHtml: renderContext.resolveHtml,
        lowercaseAuthorIds: renderContext.lowercaseAuthorIds,
        softBreakAsHardBreak: renderContext.softBreakAsHardBreak,
        insideBlockLinkTarget: renderContext.enclosingBlockLink != null,
        selectionToken: selectionToken,
      ),
      for (final List<MarkdownBlockNode> def in group.definitions)
        MarkdownFlowPadding(
          padding: indentPadding,
          child: MarkdownFlowPadding(
            padding: contentPadding,
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: themeBorderSide(theme.border, bm.definitionBarWidth),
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
  final MarkdownThemeData noteTheme = markdownContainerTheme(
    theme,
    foreground: theme.effectiveFootnoteForeground,
    fontSize: theme.fontSize * bm.footnoteFontScale,
  );
  final MarkdownBlockRenderContext noteContext = _footnoteNoteContext(
    renderContext,
    noteTheme,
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
  return FirstChildBaselineColumn(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    mayReceiveFloats: renderContext.mayReceiveFloats,
    children: <Widget>[
      // The rule spans the column beside a float, painted outside its image.
      MarkdownFlowRule(
        child: Padding(
          padding:
              bm.footnoteRuleTopPadding == 8.0 &&
                  bm.footnoteRuleBottomPadding == 10.0
              ? const EdgeInsets.only(top: 8.0, bottom: 10.0)
              : EdgeInsets.only(
                  top: bm.footnoteRuleTopPadding,
                  bottom: bm.footnoteRuleBottomPadding,
                ),
          child: Container(
            height: bm.footnoteRuleThickness,
            color: theme.border,
          ),
        ),
      ),
      for (int i = 0; i < definitions.length; i++)
        MarkdownFlowPadding(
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

/// The render context of a footnote definition's blocks: [renderContext]
/// with [noteTheme], one list level deeper, as a definition is an item of
/// the footnotes' ordered list, and [MarkdownBlockRenderContext.inFootnote]
/// set, which every block inside the definition inherits.
///
/// It is the only builder of a definition's context, for a definition inside
/// the footnote section and for one built alone.
MarkdownBlockRenderContext _footnoteNoteContext(
  MarkdownBlockRenderContext renderContext,
  MarkdownThemeData noteTheme,
) => renderContext.copyWith(
  theme: noteTheme,
  listDepth: renderContext.listDepth + 1,
  inFootnote: true,
);

Widget _buildFootnoteNote(
  BuildContext context,
  FootnoteDefinitionNode definition,
  MarkdownBlockRenderContext renderContext,
  MarkdownThemeData noteTheme,
  MarkdownBlockRenderContext noteContext,
) => _wrapNestedBlockScope(
  renderContext,
  definition,
  _buildContainerBranch(
    context,
    definition,
    renderContext,
    (BuildContext context, MarkdownBlockRenderContext branchContext) =>
        _buildFootnoteDefinition(
          context,
          definition,
          branchContext,
          noteThemeOverride: noteTheme,
          noteContextOverride: noteContext,
        ),
  ),
);

Widget _buildFootnoteDefinition(
  BuildContext context,
  FootnoteDefinitionNode node,
  MarkdownBlockRenderContext renderContext, {
  MarkdownThemeData? noteThemeOverride,
  MarkdownBlockRenderContext? noteContextOverride,
}) {
  final MarkdownBlockRenderContext effectiveContext = _ensureNestedInsetContext(
    context,
    node,
    renderContext,
  );
  final MarkdownThemeData theme = effectiveContext.theme;
  final MarkdownBlockMetrics bm = theme.blockMetrics;
  final MarkdownThemeData noteTheme =
      noteThemeOverride ??
      markdownContainerTheme(
        theme,
        foreground: theme.effectiveFootnoteForeground,
        fontSize: theme.fontSize * bm.footnoteFontScale,
      );
  MarkdownBlockRenderContext noteContext =
      noteContextOverride ?? _footnoteNoteContext(effectiveContext, noteTheme);
  if (noteContextOverride != null) {
    if (effectiveContext.nestedInsetMemo != null) {
      noteContext = noteContext.withNestedInsetMemo(
        effectiveContext.nestedInsetMemo!,
      );
    } else if (effectiveContext.nestedInsetCheckedShallow) {
      noteContext = noteContext.withShallowNestedSubtree();
    }
  }

  void navigateBack(int occurrence) {
    final String suffix = occurrence > 1 ? '-$occurrence' : '';
    final String refSlug = 'fnref-${node.label}$suffix';
    final MarkdownController? ctrl = effectiveContext.controller;
    if (ctrl != null) {
      unawaited(ctrl.scrollToAnchor(refSlug, revealCollapsed: true));
    } else {
      effectiveContext.delegates.onTapLink?.call('#$refSlug', null);
    }
  }

  FootnoteBackLinkRun backLinkRun({required bool leadingSpace}) =>
      FootnoteBackLinkRun(
        label: node.label,
        index: node.index,
        count: node.referenceCount > 0 ? node.referenceCount : 1,
        leadingSpace: leadingSpace,
        onNavigate: navigateBack,
      );

  // The back-links as a line of their own, after the last block or as the
  // definition's only line.
  Widget backLinkLine() => MarkdownInlineText(
    nodes: const <MarkdownInlineNode>[],
    baseStyle: noteTheme.bodyTextStyle(),
    theme: noteTheme,
    delegates: noteContext.delegates,
    urlPolicy: noteContext.urlPolicy,
    controller: noteContext.controller,
    textAlign: noteContext.textAlign,
    environment: noteContext.environment,
    backLinkRun: backLinkRun(leadingSpace: false),
    resolveHtml: noteContext.resolveHtml,
    lowercaseAuthorIds: noteContext.lowercaseAuthorIds,
    softBreakAsHardBreak: noteContext.softBreakAsHardBreak,
    insideBlockLinkTarget: noteContext.enclosingBlockLink != null,
    flowText: noteContext.mayReceiveFloats,
    mayReceiveFloats: noteContext.mayReceiveFloats,
  );

  final Widget bodyContent;
  switch (footnoteBackrefPlacement(node)) {
    case FootnoteBackrefPlacement.joinLastParagraph:
      final ParagraphNode lastBlock = node.children.last as ParagraphNode;
      final Widget trailingParagraph = _wrapNestedBlockScope(
        noteContext,
        lastBlock,
        buildFastOrRichInlineText(
          context,
          mayReceiveFloats: noteContext.mayReceiveFloats,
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
          backLinkRun: backLinkRun(
            leadingSpace: footnoteBackrefLeadingSpace(
              node,
              resolveHtml: noteContext.resolveHtml,
              softBreakAsHardBreak: noteContext.softBreakAsHardBreak,
            ),
          ),
          positionSpan: noteContext.inlinePositionSpan,
          resolveHtml: noteContext.resolveHtml,
          lowercaseAuthorIds: noteContext.lowercaseAuthorIds,
          softBreakAsHardBreak: noteContext.softBreakAsHardBreak,
          insideBlockLinkTarget: noteContext.enclosingBlockLink != null,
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
        final bool hasVisibleLeading = VisibleBlocks(
          leadingBlocks,
          showFrontmatter: false,
          fallbackOptions: noteContext.documentOptions,
        ).anyVisible();
        bodyContent = FirstChildBaselineColumn(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          mayReceiveFloats: noteContext.mayReceiveFloats,
          children: <Widget>[
            if (hasVisibleLeading)
              MarkdownFlowPadding(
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
    case FootnoteBackrefPlacement.afterLastBlock
        when _joinsFootnoteInlineGroupAsList(node.children.last):
      // The last block is a bullet list drawn as an inline block: the
      // back-links follow it on its last line, in its inline group's run.
      bodyContent = _buildBlockColumn(
        context,
        node.children,
        noteContext,
        trailingBackLinks: backLinkRun(leadingSpace: false),
      );
    case FootnoteBackrefPlacement.afterLastBlock:
      bodyContent = FirstChildBaselineColumn(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        mayReceiveFloats: noteContext.mayReceiveFloats,
        children: <Widget>[
          _buildBlockColumn(context, node.children, noteContext),
          bm.footnoteTrailingWrapTopGap == 2.0
              ? const SizedBox(height: 2.0)
              : SizedBox(height: bm.footnoteTrailingWrapTopGap),
          backLinkLine(),
        ],
      );
    case FootnoteBackrefPlacement.alone:
      bodyContent = backLinkLine();
  }

  final Widget anchor = MarkdownAnchorTarget(
    slugs: <String>['fn-${node.label}'],
    controller: effectiveContext.controller,
    // The number is the definition's marker, as an ordered list item's is.
    child: MarkdownItemRow(
      mayReceiveFloats: noteContext.mayReceiveFloats,
      alignsBaselines: false,
      children: <Widget>[
        SizedBox(
          width: bm.footnoteGutterWidth,
          child: _footnoteOrdinal(context, node, effectiveContext, noteTheme),
        ),
        bm.footnoteGutterGap == 8.0
            ? const SizedBox(width: 8.0)
            : SizedBox(width: bm.footnoteGutterGap),
        Expanded(child: bodyContent),
      ],
    ),
  );
  if (effectiveContext.nestedInsetMemo == null) {
    return anchor;
  }
  return _maybeWrapNestedContainerOverflow(
    context,
    node,
    effectiveContext,
    ownInset: containerHorizontalInsets(
      node,
      theme,
      theme.fontSize,
      TextScaler.noScaling,
    ).fixed,
    child: anchor,
  );
}

/// The number of footnote definition [node] in its gutter, drawn in
/// [noteTheme]'s body style in the muted colour.
///
/// The number is a marker, as an ordered list's is: find never searches it,
/// so the definition's leaves align with its rendered text. Selection covers
/// it under source copy; under rendered copy, whose text has no counterpart
/// for it, it is excluded from selection.
Widget _footnoteOrdinal(
  BuildContext context,
  FootnoteDefinitionNode node,
  MarkdownBlockRenderContext renderContext,
  MarkdownThemeData noteTheme,
) {
  final MarkdownRenderEnvironment env =
      renderContext.environment ?? MarkdownRenderEnvironment.resolve(context);
  final bool renderedCopy =
      renderContext.renderOptions.copyTextStyle == MarkdownTextStyle.rendered;
  final TextStyle style = env.resolveTextStyle(
    noteTheme.bodyTextStyle(color: renderContext.theme.muted),
  );
  final String label = '${node.index > 0 ? node.index : 1}.';
  final Widget ordinal = FastMarkdownText(
    span: TextSpan(text: label, style: style),
    plainText: label,
    effectiveStyle: style,
    resolvedTextAlign: TextAlign.end,
    resolvedTextDirection: env.textDirection,
    resolvedTextScaler: env.textScaler,
    resolvedLocale: env.locale,
    selectionRegistrar: renderedCopy ? null : env.selectionRegistrar,
    selectionColor: env.selectionColor,
    selectionMouseCursor: env.selectionMouseCursor,
    findable: false,
  );
  return renderedCopy ? SelectionContainer.disabled(child: ordinal) : ordinal;
}

/// Builds a block resolved directly inside an HTML block. A heading there
/// keeps its anchor registration and takes the enclosing HTML block's
/// top-level status for [MarkdownHeadingSemantics.topLevel].
Widget _buildHtmlChildBlock(
  BuildContext context,
  MarkdownBlockNode block,
  MarkdownBlockRenderContext renderContext, {
  required bool emitTopLevelSemantics,
  bool suppressHeadingDivider = false,
  bool suppressHeadingTopPadding = false,
  MarkdownRowSlice? slice,
}) {
  final MarkdownBlockRenderContext childContext =
      !renderContext.resolveHtml && renderContext.nestedBlockWrap != 0
      ? renderContext.withSuppressNestedBlockScope()
      : renderContext;
  return buildMarkdownBlockWidget(
    context,
    block,
    childContext,
    emitTopLevelSemantics: block is HeadingNode ? emitTopLevelSemantics : null,
    suppressHeadingDivider: suppressHeadingDivider,
    suppressHeadingTopPadding: suppressHeadingTopPadding,
    slice: slice,
  );
}

Widget _buildHtmlBlockFallback(
  BuildContext context,
  HtmlBlockNode node,
  MarkdownBlockRenderContext renderContext, {
  bool emitTopLevelSemantics = false,
  MarkdownRowSlice? slice,
}) {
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
  final List<MarkdownBlockNode> blocks = fragment.blocks;
  if (slice != null) {
    // A row of a split run: the row that closes the run draws its notices
    // after the run's last blocks.
    final Widget part = _buildHtmlFragmentBlocks(
      context,
      node,
      blocks,
      htmlRenderContext,
      emitTopLevelSemantics: emitTopLevelSemantics,
      slice: slice,
    );
    final List<MarkdownOmission> notices = slice.notices;
    if (notices.isEmpty) {
      return part;
    }
    return FirstChildBaselineColumn(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      mayReceiveFloats: renderContext.mayReceiveFloats,
      children: <Widget>[
        part,
        for (int i = 0; i < notices.length; i++)
          buildOmissionNotice(
            context,
            notices[i],
            renderContext,
            spaceAbove: i > 0 || _htmlBlocksDraw(node, blocks, renderContext),
          ),
      ],
    );
  }
  if (!htmlRestFollowsFragment(fragment)) {
    return blocks.isEmpty
        ? const SizedBox.shrink()
        : _buildHtmlFragmentBlocks(
            context,
            node,
            blocks,
            htmlRenderContext,
            emitTopLevelSemantics: emitTopLevelSemantics,
          );
  }
  // A budget stopped the conversion and no kept block carries the rest, so
  // its notice follows the kept blocks here, with no space above it when
  // they draw nothing.
  final Widget notice = buildOmissionNotice(
    context,
    htmlBlockRestOmissions.single,
    renderContext,
    spaceAbove: _htmlBlocksDraw(node, blocks, renderContext),
  );
  if (blocks.isEmpty) {
    return notice;
  }
  return FirstChildBaselineColumn(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    mayReceiveFloats: renderContext.mayReceiveFloats,
    children: <Widget>[
      _buildHtmlFragmentBlocks(
        context,
        node,
        blocks,
        htmlRenderContext,
        emitTopLevelSemantics: emitTopLevelSemantics,
      ),
      notice,
    ],
  );
}

/// Whether one of [blocks], the blocks [node]'s fragment resolved to, draws
/// content, so the notice after them keeps its space above.
bool _htmlBlocksDraw(
  HtmlBlockNode node,
  List<MarkdownBlockNode> blocks,
  MarkdownBlockRenderContext renderContext,
) =>
    blocks.isNotEmpty &&
    VisibleBlocks(
      blocks,
      showFrontmatter: false,
      fallbackOptions: htmlBlockResolutionOptions(
        node,
        renderContext.documentOptions ?? const MarkdownOptions(),
      ),
    ).anyVisible(0, blocks.length);

/// Builds the non-empty [blocks] that [node]'s fragment resolved to: the one
/// block itself, or a column of them.
Widget _buildHtmlFragmentBlocks(
  BuildContext context,
  HtmlBlockNode node,
  List<MarkdownBlockNode> blocks,
  MarkdownBlockRenderContext htmlRenderContext, {
  required bool emitTopLevelSemantics,
  MarkdownRowSlice? slice,
}) {
  if (blocks.length == 1) {
    return _buildHtmlChildBlock(
      context,
      blocks.first,
      htmlRenderContext,
      emitTopLevelSemantics: emitTopLevelSemantics,
      slice: slice?.inner,
    );
  }
  final MarkdownOptions effectiveOptions = htmlBlockResolutionOptions(
    node,
    htmlRenderContext.documentOptions ?? const MarkdownOptions(),
  );
  return _buildBlockColumn(
    context,
    blocks,
    htmlRenderContext,
    spacing: htmlRenderContext.theme.blockSpacing,
    fallbackOptions: effectiveOptions,
    childBuilder:
        (
          BuildContext ctx,
          MarkdownBlockNode block,
          MarkdownBlockRenderContext childContext, {
          bool suppressHeadingDivider = false,
          bool suppressHeadingTopPadding = false,
          MarkdownRowSlice? slice,
        }) => _buildHtmlChildBlock(
          ctx,
          block,
          childContext,
          emitTopLevelSemantics: emitTopLevelSemantics,
          suppressHeadingDivider: suppressHeadingDivider,
          suppressHeadingTopPadding: suppressHeadingTopPadding,
          slice: slice,
        ),
    reuseFacts: emitTopLevelSemantics,
    isMarginTransparentContainer: true,
    slice: slice,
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
    case AlertNode():
      if (delegates.alertBuilder != null) {
        return true;
      }
    case TableNode():
      if (_tableRowUsesConsumerBuilder(block.headers, delegates)) {
        return true;
      }
      for (final List<TableCellNode> row in block.rows) {
        if (_tableRowUsesConsumerBuilder(row, delegates)) {
          return true;
        }
      }
      if (!tableHoldsBlocks(block)) {
        return false;
      }
    case DetailsBlockNode():
      if (_inlinesUseConsumerBuilder(block.summaryInlines, delegates)) {
        return true;
      }
    case FigureBlockNode():
      if (_inlinesUseConsumerBuilder(block.captionInlines, delegates)) {
        return true;
      }
    case DefinitionListNode():
      if (delegates.definitionListBuilder != null) {
        return true;
      }
      for (final DefinitionGroup group in block.groups) {
        if (_inlinesUseConsumerBuilder(group.term, delegates)) {
          return true;
        }
      }
    case FootnoteSectionNode():
      if (delegates.footnoteSectionBuilder != null) {
        return true;
      }
    case BlockQuoteNode():
    case AlignedBlockNode():
    case ListNode():
    case ListItemNode():
    case FootnoteDefinitionNode():
      break;
  }
  bool found = false;
  forEachChildBlockList(block, (List<MarkdownBlockNode> children) {
    if (!found && _blocksUseConsumerBuilder(children, delegates)) {
      found = true;
    }
  });
  return found;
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
