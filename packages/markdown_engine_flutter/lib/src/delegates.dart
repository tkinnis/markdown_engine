import 'dart:typed_data' show Uint8List;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AbbrInlineNode,
        AlertNode,
        CodeBlockNode,
        DefinitionListNode,
        FootnoteSectionNode,
        FrontmatterNode,
        ImageNode,
        MarkdownOmission,
        MarkdownOptions,
        MarkdownUrlPolicy,
        MathBlockNode,
        MathInlineNode,
        isRemoteImageAddress;

import 'image_sizing.dart' show markdownPercentFraction, sizeMarkdownImage;

/// Policy governing whether remote (`http://`, `https://`, or protocol-relative)
/// images are blocked, require explicit user consent, or load automatically.
enum MarkdownImagePolicy {
  /// Never load remote images; render a non-network placeholder instead.
  block,

  /// Display an interactive placeholder allowing the user to approve loading.
  ask,

  /// Load remote images permitted by [MarkdownUrlPolicy].
  load,
}

/// Builder returning a custom [InlineSpan] for an inline LaTeX [MathInlineNode].
///
/// The enclosing [linkRecognizer] is passed when the math span sits inside an
/// active sanitized hyperlink so tapping the formula can trigger the link.
typedef MarkdownMathInlineBuilder = InlineSpan Function(
  BuildContext context,
  MathInlineNode node,
  TextStyle style,
  GestureRecognizer? linkRecognizer,
);

/// Builder returning a custom widget for a display LaTeX [MathBlockNode].
typedef MarkdownMathBlockBuilder = Widget Function(
  BuildContext context,
  MathBlockNode node,
);

/// Builder optionally returning a diagram widget for a fenced [CodeBlockNode]
/// (for example `mermaid` blocks), or `null` to fall back to code rendering.
typedef MarkdownDiagramBuilder = Widget? Function(
  BuildContext context,
  CodeBlockNode node,
);

/// Builder returning a custom widget for a [CodeBlockNode].
typedef MarkdownCodeBlockBuilder = Widget Function(
  BuildContext context,
  CodeBlockNode node,
);

/// Narrows the URL policy for links: returns `false` to refuse [destination].
///
/// A filter can only narrow: a link is live when the effective
/// [MarkdownUrlPolicy] allows the destination and the filter accepts it. It
/// must be pure and cheap, and it is called when a link is built and again
/// when it is tapped.
typedef MarkdownLinkFilter = bool Function(String destination);

/// Why the engine would not draw an image, reported on
/// [MarkdownImageRequest.refusal].
enum MarkdownImageRefusal {
  /// The effective image policy refuses the destination (or it is empty).
  disallowedUrl,

  /// The destination is remote and [MarkdownImagePolicy.block] is in effect.
  remoteBlocked,

  /// The destination is remote, [MarkdownImagePolicy.ask] is in effect and the
  /// remote images have not been approved yet.
  remoteNeedsApproval,
}

/// Everything the engine knows about one image it is about to draw, passed to
/// a [MarkdownImageRequestBuilder].
@immutable
final class MarkdownImageRequest {
  /// Creates a [MarkdownImageRequest].
  const MarkdownImageRequest({
    required this.node,
    required this.destination,
    this.linkDestination,
    this.refusal,
    this.textStyle,
  });

  /// The image to draw. For a `<picture>` this is the synthetic [ImageNode]
  /// built from the source chosen for the active brightness, carrying its
  /// `width`, `height`, `widthText`, `heightText` and `align`.
  final ImageNode node;

  /// [ImageNode.destination] after whitespace and control stripping: the string
  /// the image policy judged.
  final String destination;

  /// The destination of the enclosing live link, or `null` when the image is
  /// not inside a link or the link is refused.
  ///
  /// It is set inside a `<sub>` or `<sup>` in a link too. When it is set, the
  /// builder's widget takes part in the link's semantics node as
  /// [MarkdownImageRequestBuilder] describes.
  final String? linkDestination;

  /// Why the engine would not draw the image, or `null` when it would.
  final MarkdownImageRefusal? refusal;

  /// The resolved [TextStyle] of the text run or paragraph the image sits in
  /// (for example, the heading's scaled style inside a heading, the link's
  /// coloured style inside a live link, or the container's muted or scaled
  /// paragraph style when the image stands alone in a block quote or
  /// footnote), or `null` only when built outside a text context.
  final TextStyle? textStyle;

  /// The width as a fraction of the available width when [ImageNode.widthText]
  /// is a percentage, else `null`.
  ///
  /// The grammar is digits with an optional fractional part, optional
  /// whitespace before the `%`, and nothing else: `50%` is `0.5`, `12.5%` is
  /// `0.125`, `150%` is clamped to `1.0`, and `0%`, `+50%` and `50` are
  /// `null`. See [sizeMarkdownImage] to apply it.
  double? get widthFraction => markdownPercentFraction(node.widthText);
}

/// Builder that may replace how an image is drawn, with the refusal state and
/// the enclosing link.
///
/// Return `null` to let the engine continue: [MarkdownBuilderDelegates.imageBuilder]
/// runs for an image the engine would draw, and the engine's placeholder is
/// drawn for a refused one.
///
/// Inside a live link the builder's widget, like an [MarkdownImageBuilder]'s,
/// takes part in the link's semantics node. When the widget is all the link
/// holds, the link is that one node:
///
/// * its labels name the link;
/// * its flags join the link's, so an [Image] with a `semanticLabel` brings
///   the image flag, which some platforms announce instead of the link;
/// * a control inside it gets no node of its own, and activating it follows
///   the link.
///
/// When the link also holds text or other widgets, the link is one node of
/// its paragraph's text with the widget's nodes inside it: the widget's
/// labels join the link's name in reading order, and a node the widget forms
/// itself, such as a `Semantics(container: true)` or a control, stays a node
/// of its own inside the link's node. The engine's own card for an image
/// held back for approval is a node and a Tab stop of its own between the
/// link's pieces.
///
/// A builder that draws a linked image names it with a plain label, such as
/// `Semantics(label: ...)` over an [Image] with `excludeFromSemantics: true`,
/// and reads [MarkdownImageRequest.linkDestination] to know it is linked.
///
/// The builder can be called twice for one image in one build: for a remote
/// image awaiting approval inside a link with an action, the paragraph asks
/// it while building its text, to learn whether the engine's card is drawn,
/// and again when the image's widget is built. A builder answers from the
/// request alone, without side effects, so the two calls agree.
typedef MarkdownImageRequestBuilder = Widget? Function(
  BuildContext context,
  MarkdownImageRequest request,
);

/// Builder that draws a whole GitHub-style alert.
///
/// [body] is the engine-built column of the alert's children, or
/// `SizedBox.shrink()` when the alert has none. The builder returns the entire
/// alert: title, icon, border and padding. The engine adds no chrome, no
/// `Semantics` and no selection exclusion around the result, so a builder that
/// wants the default accessibility label supplies its own (for example
/// `Semantics(container: true, label: 'Note alert')`).
typedef MarkdownAlertBuilder = Widget Function(
  BuildContext context,
  AlertNode node,
  Widget body,
);

/// Builder that draws the footnote section.
///
/// [notes] holds one engine-built footnote definition per
/// [FootnoteSectionNode.definitions] entry, in order, each with its anchor
/// target, ordinal gutter, back-links and nested block scope. The builder
/// replaces only the section chrome: the rule and the spacing between notes.
typedef MarkdownFootnoteSectionBuilder = Widget Function(
  BuildContext context,
  FootnoteSectionNode node,
  List<Widget> notes,
);

/// Builder that draws a definition list.
///
/// [items] holds one engine-built widget per [DefinitionListNode.groups]
/// entry: the term plus its indented definitions. The builder replaces the
/// spacing between groups and the container.
typedef MarkdownDefinitionListBuilder = Widget Function(
  BuildContext context,
  DefinitionListNode node,
  List<Widget> items,
);

/// Builder that draws a shown frontmatter card.
///
/// It replaces the whole card and is not called when the frontmatter is
/// hidden.
typedef MarkdownFrontmatterBuilder = Widget Function(
  BuildContext context,
  FrontmatterNode node,
);

/// Builder that draws the notice for content a limit left out of a block.
///
/// The views call it once for each omission they draw, in drawing order, and
/// draw its result in place of the default notice. The engine wraps the
/// result so that it registers no selectable: selection and find pass over it.
typedef MarkdownOmissionBuilder = Widget Function(
  BuildContext context,
  MarkdownOmission omission,
);

/// Builder that decorates an abbreviation.
///
/// [child] is the engine-built label: the abbreviation's text with its dotted
/// underline. The result is drawn as one atomic inline placeholder standing
/// for the abbreviation's text, in place of the in-run dotted text whose title
/// shows on hover or long press.
typedef MarkdownAbbrBuilder = Widget Function(
  BuildContext context,
  AbbrInlineNode node,
  Widget child,
);

/// Builder returning a custom widget for an allowed [ImageNode].
///
/// The engine does not size the result; a builder sizes its child with
/// [sizeMarkdownImage].
///
/// Inside a live link the result takes part in the link's semantics node as
/// [MarkdownImageRequestBuilder] describes. This builder is not told whether
/// the image is linked; a [MarkdownImageRequestBuilder] is.
typedef MarkdownImageBuilder = Widget Function(
  BuildContext context,
  ImageNode node,
);

/// Callback invoked when the user taps an allowed link destination.
typedef MarkdownLinkTapCallback = void Function(
  String destination,
  String? title,
);

/// Callback invoked when the user taps an allowed `http` or `https` web URI.
typedef MarkdownWebLinkCallback = void Function(Uri uri);

/// Immutable payload describing a compiled Mermaid diagram passed to
/// [MarkdownMermaidTapCallback].
@immutable
final class MarkdownMermaidDiagram {
  /// Creates a [MarkdownMermaidDiagram] payload.
  const MarkdownMermaidDiagram({
    required this.code,
    required this.compiledBytes,
    required this.svg,
    required this.logicalSize,
    required this.semanticsLabel,
    required this.brightness,
  });

  /// Trimmed Mermaid source text for the diagram block.
  final String code;

  /// Compiled `vector_graphics` binary payload produced by `vg.encodeSvg`.
  final Uint8List compiledBytes;

  /// Self-contained flattened SVG 1.1 markup produced by `pele_dart`.
  final String svg;

  /// Intrinsic SVG viewBox dimensions in logical pixels.
  final Size logicalSize;

  /// Accessible label derived from the SVG `aria-label` or diagram type.
  final String semanticsLabel;

  /// Active Markdown theme brightness used to style the compiled diagram.
  final Brightness brightness;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownMermaidDiagram &&
          code == other.code &&
          listEquals(compiledBytes, other.compiledBytes) &&
          svg == other.svg &&
          logicalSize == other.logicalSize &&
          semanticsLabel == other.semanticsLabel &&
          brightness == other.brightness;

  @override
  int get hashCode => Object.hash(
    code,
    Object.hashAll(compiledBytes),
    svg,
    logicalSize,
    semanticsLabel,
    brightness,
  );
}

/// Callback invoked when the user taps or triggers zoom on a compiled
/// built-in Mermaid diagram.
typedef MarkdownMermaidTapCallback = void Function(
  BuildContext context,
  MarkdownMermaidDiagram diagram,
);

/// Pluggable rendering hooks and security policies for Markdown widgets.
///
/// Hold a [MarkdownBuilderDelegates] instance in `State` rather than
/// constructing fresh closures inside `State.build` so `SliverMarkdownDocument`
/// and `MarkdownView` preserve their per-block widget caches across rebuilds.
/// In Dart, two tear-offs of the same instance method on the same `State`
/// object compare equal with `==`, so `State`-method builder tear-offs keep the
/// block cache intact even if a new [MarkdownBuilderDelegates] wrapper is
/// constructed with identical configuration.
///
/// A block keeps its `MarkdownBlockNode.blockId` while it is edited between
/// unchanged neighbours, so the views update its widget in place: the
/// element and `State` of a widget a node builder returns survive edits to
/// its block. A stateful builder result must therefore take the new node in
/// `State.didUpdateWidget`; one that reads its node only in `State.initState`
/// keeps showing the content it first read.
@immutable
final class MarkdownBuilderDelegates {
  /// Creates a [MarkdownBuilderDelegates] bundle.
  const MarkdownBuilderDelegates({
    this.imagePolicy = MarkdownImagePolicy.block,
    this.remoteImagesApproved = false,
    this.onLoadRemoteImages,
    this.autoScrollToAnchors = true,
    this.enableBuiltInMath = true,
    this.enableBuiltInMermaid = true,
    this.buildersReadPositionsLate = false,
    this.mathInlineBuilder,
    this.mathBlockBuilder,
    this.diagramBuilder,
    this.codeBlockBuilder,
    this.imageBuilder,
    this.onTapLink,
    this.onOpenWebLink,
    this.onTapMermaid,
    this.urlPolicy,
    this.linkFilter,
    this.imageUrlPolicy,
    this.imageRequestBuilder,
    this.alertBuilder,
    this.footnoteSectionBuilder,
    this.definitionListBuilder,
    this.frontmatterBuilder,
    this.abbrBuilder,
    this.omissionBuilder,
  }) : _hasImageBuilder = imageBuilder != null || imageRequestBuilder != null,
       _hasInlineConsumerBuilder =
           imageBuilder != null ||
           imageRequestBuilder != null ||
           mathInlineBuilder != null ||
           abbrBuilder != null,
       _hasConsumerNodeBuilder =
           mathInlineBuilder != null ||
           mathBlockBuilder != null ||
           diagramBuilder != null ||
           codeBlockBuilder != null ||
           imageBuilder != null ||
           imageRequestBuilder != null ||
           alertBuilder != null ||
           footnoteSectionBuilder != null ||
           definitionListBuilder != null ||
           frontmatterBuilder != null ||
           abbrBuilder != null;

  /// Policy governing remote image loading (`block` by default for privacy).
  final MarkdownImagePolicy imagePolicy;

  /// Whether remote images have been approved by the caller when [imagePolicy]
  /// is [MarkdownImagePolicy.ask].
  final bool remoteImagesApproved;

  /// Callback invoked when the user clicks "Load remote images" in
  /// [MarkdownImagePolicy.ask] mode.
  final VoidCallback? onLoadRemoteImages;

  /// Whether `#fragment` links automatically invoke
  /// `MarkdownController.scrollToAnchor` when a controller is attached.
  ///
  /// Defaults to `true`. Set to `false` when handling `#fragment` links
  /// exclusively inside [onTapLink].
  final bool autoScrollToAnchors;

  /// Whether built-in `tex_math_flutter` rendering is enabled for
  /// [MathInlineNode] and [MathBlockNode] when [mathInlineBuilder] and
  /// [mathBlockBuilder] are omitted.
  ///
  /// Defaults to `true`. Set to `false` to fall back to raw monospace LaTeX
  /// chips and display boxes.
  final bool enableBuiltInMath;

  /// Whether built-in `pele_dart` + `vector_graphics` rendering is enabled for
  /// fenced `mermaid` code blocks when [diagramBuilder] returns `null` or is
  /// omitted.
  ///
  /// Defaults to `true`. Set to `false` to render `mermaid` fences through
  /// [codeBlockBuilder] or the default code block widget.
  final bool enableBuiltInMermaid;

  /// Whether custom node builders ([codeBlockBuilder], [diagramBuilder],
  /// [imageBuilder], [mathBlockBuilder], [mathInlineBuilder], [alertBuilder],
  /// [footnoteSectionBuilder], [definitionListBuilder], [frontmatterBuilder]
  /// and [abbrBuilder]) read source
  /// positions late through `MarkdownBlockScope.spanOf` instead of capturing
  /// `node.span` during build.
  ///
  /// Defaults to `false`, rebuilding blocks that invoke custom node builders
  /// whenever the block or any nested/inline node inside it is not `identical`
  /// so a builder reading `node.span` directly always receives current spans.
  /// Set to `true` to reuse cached custom-builder subtrees across span shifts
  /// whenever `MarkdownBlockNode.contentIdentity` matches.
  final bool buildersReadPositionsLate;

  /// Optional custom renderer for inline `$...$` math nodes.
  final MarkdownMathInlineBuilder? mathInlineBuilder;

  /// Optional custom renderer for display `$$...$$` math blocks.
  final MarkdownMathBlockBuilder? mathBlockBuilder;

  /// Optional custom diagram renderer inspected before [codeBlockBuilder].
  final MarkdownDiagramBuilder? diagramBuilder;

  /// Optional custom renderer overriding the default fenced code block widget.
  final MarkdownCodeBlockBuilder? codeBlockBuilder;

  /// Optional custom renderer for images permitted by [imagePolicy] and
  /// [MarkdownUrlPolicy]. [imageRequestBuilder] runs first when set.
  ///
  /// The engine floats builder output for an image whose `align` reads as
  /// `left` or `right` but does not size it: a builder sizes its child with
  /// [sizeMarkdownImage]. When
  /// the node has a percentage width, the builder's child takes no pixel width
  /// or height of its own, because [sizeMarkdownImage] applies `height` as a
  /// cap.
  final MarkdownImageBuilder? imageBuilder;

  /// Callback invoked when any allowed link is tapped.
  final MarkdownLinkTapCallback? onTapLink;

  /// Callback invoked when an allowed `http`/`https` web link is tapped.
  final MarkdownWebLinkCallback? onOpenWebLink;

  /// Optional callback invoked when the user taps a compiled built-in Mermaid
  /// diagram at fit or activates its `"Expand diagram"` action.
  ///
  /// Compiled built-in Mermaid diagrams fit their column and carry the
  /// built-in viewer by default (`MarkdownRenderOptions.diagramViewer`). When
  /// non-null, tapping the diagram at fit and activating `"Expand diagram"`
  /// invoke this callback in place of the built-in expanded view, while
  /// keeping `"Expand diagram"` and `"Copy Mermaid source"` controls even when
  /// `MarkdownRenderOptions.diagramViewer` is `false`.
  final MarkdownMermaidTapCallback? onTapMermaid;

  /// Optional [MarkdownUrlPolicy] overriding the parsed document's URL policy
  /// for interactive link and image gating.
  final MarkdownUrlPolicy? urlPolicy;

  /// Optional filter that narrows which links are live, on top of the
  /// effective [MarkdownUrlPolicy].
  ///
  /// A link is live when the policy allows its destination and the filter
  /// returns `true`; the filter never widens the policy. It receives the
  /// destination after whitespace and control normalisation, applies to
  /// `#fragment` links too, and covers Markdown links, autolinks, reference
  /// links, HTML `<a href>` (with `resolveHtml`) and math `\href`. Links the
  /// engine generates for footnotes are not filtered.
  ///
  /// The filter must be pure and cheap. Built spans are cached against
  /// delegate equality, so the filter is re-evaluated only when the delegates
  /// compare unequal; a consumer whose answer changes must pass a new
  /// instance.
  final MarkdownLinkFilter? linkFilter;

  /// Optional [MarkdownUrlPolicy] overriding the policy that gates rendered
  /// images.
  ///
  /// See [resolveImageUrlPolicy] for how this layers with [urlPolicy] and the
  /// document's own policies.
  final MarkdownUrlPolicy? imageUrlPolicy;

  /// Optional builder that receives every image together with its refusal
  /// state and enclosing link.
  ///
  /// It runs before [imageBuilder]: when it returns `null`, [imageBuilder]
  /// runs for an image the engine would draw, and the engine's placeholder
  /// (including "Load remote images") is drawn for a refused one. It is called
  /// for refused images too, with [MarkdownImageRequest.refusal] set. It
  /// replaces nothing when unset.
  ///
  /// The engine floats builder output for an image whose `align` reads as
  /// `left` or `right` but does not size it: a builder sizes its child with
  /// [sizeMarkdownImage]. When
  /// the node has a percentage width, the builder's child takes no pixel width
  /// or height of its own, because [sizeMarkdownImage] applies `height` as a
  /// cap; a builder applies `node.width` and `node.height` itself only when
  /// [MarkdownImageRequest.widthFraction] is `null`.
  final MarkdownImageRequestBuilder? imageRequestBuilder;

  /// Optional builder that draws a whole alert; see [MarkdownAlertBuilder].
  ///
  /// Called only for an [AlertNode]: under `alertPlacement: topLevel` a quoted
  /// alert stays a block quote and never reaches it. Replaces the engine's
  /// alert chrome, including its semantics label. Runs at build time.
  ///
  /// Find colours matched text in the builder's output over the fills the
  /// builder draws with `DecoratedBox` or `Container(decoration:)`; a
  /// `ColoredBox` or `Container(color:)` fill is not read, and with no read
  /// fill the text is coloured over the theme's `effectivePageBackground`.
  final MarkdownAlertBuilder? alertBuilder;

  /// Optional builder that draws the footnote section; see
  /// [MarkdownFootnoteSectionBuilder].
  ///
  /// Not called when the section has no definitions. Anchor registration for
  /// `fn-<label>` stays inside the engine-built notes.
  ///
  /// Find colours matched text in the builder's output over the fills the
  /// builder draws with `DecoratedBox` or `Container(decoration:)`; a
  /// `ColoredBox` or `Container(color:)` fill is not read, and with no read
  /// fill the text is coloured over the theme's `effectivePageBackground`.
  final MarkdownFootnoteSectionBuilder? footnoteSectionBuilder;

  /// Optional builder that draws a definition list; see
  /// [MarkdownDefinitionListBuilder].
  ///
  /// Not called when the list has no groups.
  ///
  /// Find colours matched text in the builder's output over the fills the
  /// builder draws with `DecoratedBox` or `Container(decoration:)`; a
  /// `ColoredBox` or `Container(color:)` fill is not read, and with no read
  /// fill the text is coloured over the theme's `effectivePageBackground`.
  final MarkdownDefinitionListBuilder? definitionListBuilder;

  /// Optional builder that draws a shown frontmatter card; see
  /// [MarkdownFrontmatterBuilder].
  ///
  /// Never called when `showFrontmatter` is `false`. Under
  /// `copyTextStyle: rendered` the card copies whole as its rendered text,
  /// whatever the builder draws. Replaces the engine's semantics label.
  final MarkdownFrontmatterBuilder? frontmatterBuilder;

  /// Optional builder that decorates an abbreviation; see
  /// [MarkdownAbbrBuilder].
  ///
  /// Called for `*[X]: title` abbreviations and for HTML `<abbr title>` pairs.
  /// A node for an HTML pair is synthetic: it is created at each build, equal
  /// to another only by value, with the open tag's span and the pair's inner
  /// nodes as children. The context is the enclosing paragraph's. The engine
  /// still wraps the result in one semantics node holding the abbreviation's
  /// text and title, and in the enclosing link. Beyond the inline HTML nesting
  /// limit the engine draws the abbreviation in the run, with no title, and
  /// does not call it.
  final MarkdownAbbrBuilder? abbrBuilder;

  /// Optional builder that draws an omitted-content notice; see
  /// [MarkdownOmissionBuilder].
  ///
  /// Called for each notice the views draw below a block whose content a
  /// limit left out, in drawing order, and never for a block with nothing
  /// omitted. Its result replaces the default notice; the engine keeps it out
  /// of selection and find.
  final MarkdownOmissionBuilder? omissionBuilder;

  final bool _hasImageBuilder;
  final bool _hasInlineConsumerBuilder;
  final bool _hasConsumerNodeBuilder;

  /// Whether [imageBuilder] or [imageRequestBuilder] is set. Not part of `==`.
  bool get hasImageBuilder => _hasImageBuilder;

  /// Returns a copy of these delegates with selected fields replaced.
  MarkdownBuilderDelegates copyWith({
    MarkdownImagePolicy? imagePolicy,
    bool? remoteImagesApproved,
    VoidCallback? onLoadRemoteImages,
    bool? autoScrollToAnchors,
    bool? enableBuiltInMath,
    bool? enableBuiltInMermaid,
    bool? buildersReadPositionsLate,
    MarkdownMathInlineBuilder? mathInlineBuilder,
    MarkdownMathBlockBuilder? mathBlockBuilder,
    MarkdownDiagramBuilder? diagramBuilder,
    MarkdownCodeBlockBuilder? codeBlockBuilder,
    MarkdownImageBuilder? imageBuilder,
    MarkdownLinkTapCallback? onTapLink,
    MarkdownWebLinkCallback? onOpenWebLink,
    MarkdownMermaidTapCallback? onTapMermaid,
    MarkdownUrlPolicy? urlPolicy,
    MarkdownLinkFilter? linkFilter,
    MarkdownUrlPolicy? imageUrlPolicy,
    MarkdownImageRequestBuilder? imageRequestBuilder,
    MarkdownAlertBuilder? alertBuilder,
    MarkdownFootnoteSectionBuilder? footnoteSectionBuilder,
    MarkdownDefinitionListBuilder? definitionListBuilder,
    MarkdownFrontmatterBuilder? frontmatterBuilder,
    MarkdownAbbrBuilder? abbrBuilder,
    MarkdownOmissionBuilder? omissionBuilder,
  }) {
    return MarkdownBuilderDelegates(
      imagePolicy: imagePolicy ?? this.imagePolicy,
      remoteImagesApproved: remoteImagesApproved ?? this.remoteImagesApproved,
      onLoadRemoteImages: onLoadRemoteImages ?? this.onLoadRemoteImages,
      autoScrollToAnchors: autoScrollToAnchors ?? this.autoScrollToAnchors,
      enableBuiltInMath: enableBuiltInMath ?? this.enableBuiltInMath,
      enableBuiltInMermaid: enableBuiltInMermaid ?? this.enableBuiltInMermaid,
      buildersReadPositionsLate:
          buildersReadPositionsLate ?? this.buildersReadPositionsLate,
      mathInlineBuilder: mathInlineBuilder ?? this.mathInlineBuilder,
      mathBlockBuilder: mathBlockBuilder ?? this.mathBlockBuilder,
      diagramBuilder: diagramBuilder ?? this.diagramBuilder,
      codeBlockBuilder: codeBlockBuilder ?? this.codeBlockBuilder,
      imageBuilder: imageBuilder ?? this.imageBuilder,
      onTapLink: onTapLink ?? this.onTapLink,
      onOpenWebLink: onOpenWebLink ?? this.onOpenWebLink,
      onTapMermaid: onTapMermaid ?? this.onTapMermaid,
      urlPolicy: urlPolicy ?? this.urlPolicy,
      linkFilter: linkFilter ?? this.linkFilter,
      imageUrlPolicy: imageUrlPolicy ?? this.imageUrlPolicy,
      imageRequestBuilder: imageRequestBuilder ?? this.imageRequestBuilder,
      alertBuilder: alertBuilder ?? this.alertBuilder,
      footnoteSectionBuilder:
          footnoteSectionBuilder ?? this.footnoteSectionBuilder,
      definitionListBuilder:
          definitionListBuilder ?? this.definitionListBuilder,
      frontmatterBuilder: frontmatterBuilder ?? this.frontmatterBuilder,
      abbrBuilder: abbrBuilder ?? this.abbrBuilder,
      omissionBuilder: omissionBuilder ?? this.omissionBuilder,
    );
  }

  /// Resolves the effective [MarkdownUrlPolicy] against [fallback].
  MarkdownUrlPolicy resolveUrlPolicy(MarkdownUrlPolicy fallback) =>
      urlPolicy ?? fallback;

  /// Resolves the effective [MarkdownUrlPolicy] that gates rendered images for
  /// a document parsed with [options].
  ///
  /// The first set of these wins: [imageUrlPolicy], then [urlPolicy], then
  /// [MarkdownOptions.effectiveImageUrlPolicy] (the document's
  /// `imageUrlPolicy`, else its `urlPolicy`). Render-time overrides outrank
  /// the document's parse-time policies, so a [urlPolicy] that narrows links
  /// narrows images too, and the document's `imageUrlPolicy` cannot widen
  /// what a render-time policy refuses.
  MarkdownUrlPolicy resolveImageUrlPolicy(MarkdownOptions options) =>
      imageUrlPolicy ?? urlPolicy ?? options.effectiveImageUrlPolicy;

  /// Normalizes [destination] by unwrapping optional angle brackets (`<...>`)
  /// and stripping control, whitespace, and invisible zero-width characters.
  static String normalizeUrlDestination(String destination) {
    String working = _stripControlAndWhitespaceForUrl(destination);
    if (working.length >= 2 &&
        working.codeUnitAt(0) == 0x3C &&
        working.codeUnitAt(working.length - 1) == 0x3E) {
      working = _stripControlAndWhitespaceForUrl(
        working.substring(1, working.length - 1),
      );
    }
    return working;
  }

  /// Returns whether [destination] points to a remote or external URI address
  /// by forwarding to [isRemoteImageAddress].
  static bool isRemoteImageUrl(String destination) =>
      isRemoteImageAddress(destination);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownBuilderDelegates &&
          imagePolicy == other.imagePolicy &&
          remoteImagesApproved == other.remoteImagesApproved &&
          onLoadRemoteImages == other.onLoadRemoteImages &&
          autoScrollToAnchors == other.autoScrollToAnchors &&
          enableBuiltInMath == other.enableBuiltInMath &&
          enableBuiltInMermaid == other.enableBuiltInMermaid &&
          buildersReadPositionsLate == other.buildersReadPositionsLate &&
          mathInlineBuilder == other.mathInlineBuilder &&
          mathBlockBuilder == other.mathBlockBuilder &&
          diagramBuilder == other.diagramBuilder &&
          codeBlockBuilder == other.codeBlockBuilder &&
          imageBuilder == other.imageBuilder &&
          onTapLink == other.onTapLink &&
          onOpenWebLink == other.onOpenWebLink &&
          onTapMermaid == other.onTapMermaid &&
          urlPolicy == other.urlPolicy &&
          linkFilter == other.linkFilter &&
          imageUrlPolicy == other.imageUrlPolicy &&
          imageRequestBuilder == other.imageRequestBuilder &&
          alertBuilder == other.alertBuilder &&
          footnoteSectionBuilder == other.footnoteSectionBuilder &&
          definitionListBuilder == other.definitionListBuilder &&
          frontmatterBuilder == other.frontmatterBuilder &&
          abbrBuilder == other.abbrBuilder &&
          omissionBuilder == other.omissionBuilder;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    imagePolicy,
    remoteImagesApproved,
    onLoadRemoteImages,
    autoScrollToAnchors,
    enableBuiltInMath,
    enableBuiltInMermaid,
    buildersReadPositionsLate,
    mathInlineBuilder,
    mathBlockBuilder,
    diagramBuilder,
    codeBlockBuilder,
    imageBuilder,
    onTapLink,
    onOpenWebLink,
    onTapMermaid,
    urlPolicy,
    linkFilter,
    imageUrlPolicy,
    imageRequestBuilder,
    alertBuilder,
    footnoteSectionBuilder,
    definitionListBuilder,
    frontmatterBuilder,
    abbrBuilder,
    omissionBuilder,
  ]);
}

/// Returns [delegates] with the document's image policy bound into
/// [MarkdownBuilderDelegates.imageUrlPolicy] when [options] sets one that the
/// delegates do not override.
///
/// Returns [delegates] itself, with no copy, when [options] has no
/// `imageUrlPolicy` or the delegates already carry one.
MarkdownBuilderDelegates bindDocumentImagePolicy(
  MarkdownBuilderDelegates delegates,
  MarkdownOptions options,
) {
  if (options.imageUrlPolicy == null || delegates.imageUrlPolicy != null) {
    return delegates;
  }
  return delegates.copyWith(
    imageUrlPolicy: delegates.resolveImageUrlPolicy(options),
  );
}

/// Returns whether [delegates] configures any custom consumer node builder
/// that may capture AST source positions during build.
bool hasConsumerNodeBuilders(MarkdownBuilderDelegates delegates) =>
    delegates._hasConsumerNodeBuilder;

/// Returns whether [delegates] configures a builder that runs for an inline
/// node: an image, inline math or an abbreviation.
bool hasInlineConsumerBuilders(MarkdownBuilderDelegates delegates) =>
    delegates._hasInlineConsumerBuilder;

/// Strips ASCII/Unicode control, whitespace, and invisible zero-width
/// characters from [input] without unwrapping `<...>` angle brackets.
String stripUrlControlAndWhitespace(String input) =>
    _stripControlAndWhitespaceForUrl(input);

String _stripControlAndWhitespaceForUrl(String input) {
  StringBuffer? out;
  int last = 0;
  for (int i = 0; i < input.length; i++) {
    final int cu = input.codeUnitAt(i);
    if (_isStrippedUrlChar(cu)) {
      out ??= StringBuffer();
      if (i > last) {
        out.write(input.substring(last, i));
      }
      last = i + 1;
    }
  }
  if (out == null) {
    return input;
  }
  if (last < input.length) {
    out.write(input.substring(last));
  }
  return out.toString();
}

bool _isStrippedUrlChar(int cu) {
  if (cu <= 0x20 || cu == 0x7F) {
    return true;
  }
  if (cu < 0x80) {
    return false;
  }
  return (cu >= 0x80 && cu <= 0x9F) ||
      cu == 0x00A0 ||
      cu == 0x00AD ||
      cu == 0x034F ||
      cu == 0x061C ||
      cu == 0x1680 ||
      cu == 0x180E ||
      (cu >= 0x2000 && cu <= 0x200F) ||
      (cu >= 0x2028 && cu <= 0x202F) ||
      cu == 0x205F ||
      (cu >= 0x2060 && cu <= 0x206F) ||
      cu == 0x3000 ||
      cu == 0xFEFF;
}
