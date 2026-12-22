import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';

import 'block_renderer.dart'
    show MarkdownBlockRenderContext, buildOmissionNotice;
import 'delegates.dart';
import 'fast_text.dart' show MarkdownRenderEnvironment;
import 'sliver_markdown_document.dart' show SliverMarkdownDocument;
import 'theme.dart';

/// Whether [document] draws at least one top-level block: any block when
/// [showFrontmatter] is set, otherwise any block that is not a
/// [FrontmatterNode].
///
/// It is the visible-block half of the test a view mounts its content on,
/// and it decides whether the document notice takes the space above it and
/// who draws the view's top padding.
bool documentHasVisibleBlock(
  MarkdownDocument document, {
  required bool showFrontmatter,
}) {
  final List<MarkdownBlockNode> blocks = document.blocks;
  if (blocks.isEmpty) {
    return false;
  }
  if (showFrontmatter) {
    return true;
  }
  for (int i = 0; i < blocks.length; i++) {
    if (blocks[i] is! FrontmatterNode) {
      return true;
    }
  }
  return false;
}

const MarkdownOmission _documentRest = MarkdownOmission(
  kind: MarkdownOmissionKind.documentRest,
);

/// The notice for [document]'s omitted rest, through [buildOmissionNotice],
/// with the theme's block spacing above it when [spaceAbove] is set.
Widget _buildDocumentNotice(
  BuildContext context, {
  required MarkdownDocument document,
  required MarkdownThemeData? theme,
  required MarkdownBuilderDelegates delegates,
  required bool spaceAbove,
}) {
  final MarkdownThemeData resolvedTheme = theme ?? MarkdownTheme.of(context);
  final MarkdownRenderEnvironment env = MarkdownRenderEnvironment.resolve(
    context,
  );
  final MarkdownOptions options = document.options;
  final MarkdownBlockRenderContext renderContext = MarkdownBlockRenderContext(
    theme: resolvedTheme,
    delegates: bindDocumentImagePolicy(delegates, options),
    urlPolicy: delegates.resolveUrlPolicy(options.urlPolicy),
    headingSlugStyle: options.headingSlugStyle,
    resolveHtml: options.resolveHtml,
    environment: env,
    resolvedBodyStyle: env.resolveTextStyle(resolvedTheme.bodyTextStyle()),
    softBreakAsHardBreak: options.softBreakAsHardBreak,
    documentOptions: options,
  );
  return buildOmissionNotice(
    context,
    _documentRest,
    renderContext,
    spaceAbove: spaceAbove,
  );
}

/// A box that draws the notice for the rest of [document] that a budget
/// left out ([MarkdownDocument.omittedRest]), and nothing while the whole
/// document is kept.
///
/// Placed directly below a document's blocks, as a non-scrolling
/// `MarkdownView` places it, it draws the theme's block spacing above the
/// notice while the document draws a block, and no space when it draws
/// none. The notice is drawn by [MarkdownBuilderDelegates.omissionBuilder]
/// when [delegates] sets one; either way it is neither selectable nor
/// findable.
final class MarkdownOmissionNotice extends StatelessWidget {
  /// Creates a [MarkdownOmissionNotice] for [document].
  const MarkdownOmissionNotice({
    super.key,
    required this.document,
    this.theme,
    this.delegates = const MarkdownBuilderDelegates(),
    this.showFrontmatter = true,
    this.padding,
  });

  /// The document whose omitted rest the notice reports.
  final MarkdownDocument document;

  /// Optional theme overriding the ambient [MarkdownTheme].
  final MarkdownThemeData? theme;

  /// Builders, among them the [MarkdownBuilderDelegates.omissionBuilder]
  /// that draws the notice in place of the default.
  final MarkdownBuilderDelegates delegates;

  /// Whether a leading [FrontmatterNode] counts as a drawn block, as it
  /// does for a document view with the same setting.
  final bool showFrontmatter;

  /// Space around the notice while it draws.
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    if (document.omittedRest == null) {
      return const SizedBox.shrink();
    }
    final Widget notice = _buildDocumentNotice(
      context,
      document: document,
      theme: theme,
      delegates: delegates,
      spaceAbove: documentHasVisibleBlock(
        document,
        showFrontmatter: showFrontmatter,
      ),
    );
    final EdgeInsetsGeometry? pad = padding;
    return pad == null ? notice : Padding(padding: pad, child: notice);
  }
}

/// A sliver that draws the notice for the rest of [document] that a budget
/// left out ([MarkdownDocument.omittedRest]), for a host that places a
/// [SliverMarkdownDocument] in its own scroll view and this sliver after it.
///
/// While the whole document is kept it draws only [padding]'s bottom. While
/// the rest is omitted it draws the notice with the theme's block spacing
/// above it when the document draws a block, insets it by [padding]'s start
/// and end, and adds [padding]'s bottom below it; [padding]'s top is drawn
/// above the notice only while the document draws no block. So a host that
/// gives the [SliverMarkdownDocument] the same padding without its bottom
/// draws every edge of the padding once, whether the notice shows or not.
///
/// The sliver keeps its type when the rest comes or goes, so the slivers
/// before it are not built again. The notice is drawn by
/// [MarkdownBuilderDelegates.omissionBuilder] when [delegates] sets one;
/// either way it is neither selectable nor findable.
final class SliverMarkdownOmissionNotice extends StatelessWidget {
  /// Creates a [SliverMarkdownOmissionNotice] for [document].
  const SliverMarkdownOmissionNotice({
    super.key,
    required this.document,
    this.theme,
    this.delegates = const MarkdownBuilderDelegates(),
    this.showFrontmatter = true,
    this.padding,
  });

  /// The document whose omitted rest the notice reports.
  final MarkdownDocument document;

  /// Optional theme overriding the ambient [MarkdownTheme].
  final MarkdownThemeData? theme;

  /// Builders, among them the [MarkdownBuilderDelegates.omissionBuilder]
  /// that draws the notice in place of the default.
  final MarkdownBuilderDelegates delegates;

  /// Whether a leading [FrontmatterNode] counts as a drawn block, as it
  /// does for the [SliverMarkdownDocument] with the same setting.
  final bool showFrontmatter;

  /// The padding whose edges this sliver draws, as the class documentation
  /// describes.
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final EdgeInsetsGeometry? geometry = padding;
    final EdgeInsets pad = geometry == null
        ? EdgeInsets.zero
        : geometry.resolve(
            Directionality.maybeOf(context) ?? TextDirection.ltr,
          );
    if (document.omittedRest == null) {
      // With no bottom inset the sliver holds no box, so the layout each
      // change above it causes lays no box out.
      return pad.bottom == 0.0
          ? const SliverToBoxAdapter()
          : SliverToBoxAdapter(child: SizedBox(height: pad.bottom));
    }
    final bool drawsBlock = documentHasVisibleBlock(
      document,
      showFrontmatter: showFrontmatter,
    );
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          pad.left,
          drawsBlock ? 0.0 : pad.top,
          pad.right,
          pad.bottom,
        ),
        child: _buildDocumentNotice(
          context,
          document: document,
          theme: theme,
          delegates: delegates,
          spaceAbove: drawsBlock,
        ),
      ),
    );
  }
}
