import 'dart:async';

import 'package:flutter/material.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

/// The preview of a source read through a [MarkdownDocumentReader], which
/// parses a long one in a background isolate, as an application that keeps
/// its frames free while it opens a file does.
class BackgroundPreview extends StatefulWidget {
  /// Creates a [BackgroundPreview] of [source].
  const BackgroundPreview({
    super.key,
    required this.source,
    required this.options,
    required this.controller,
    required this.scrollController,
    required this.theme,
    required this.delegates,
  });

  /// The Markdown text to read.
  final String source;

  /// The options the reader parses [source] with.
  final MarkdownOptions options;

  /// The controller the outline and the inspector read the document from.
  final MarkdownController controller;

  /// The scroll position of the preview.
  final ScrollController scrollController;

  /// The theme of the preview.
  final MarkdownThemeData theme;

  /// The builders and link callbacks of the preview.
  final MarkdownBuilderDelegates delegates;

  @override
  State<BackgroundPreview> createState() => _BackgroundPreviewState();
}

class _BackgroundPreviewState extends State<BackgroundPreview> {
  final MarkdownDocumentReader _reader = MarkdownDocumentReader();

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(BackgroundPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.options != widget.options) {
      _read();
    }
  }

  @override
  void dispose() {
    _reader.dispose();
    super.dispose();
  }

  void _read() {
    unawaited(_reader.update(widget.source, options: widget.options));
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MarkdownDocument>(
      valueListenable: _reader,
      builder: (BuildContext context, MarkdownDocument document, Widget? _) =>
          MarkdownView.document(
            document: document,
            controller: widget.controller,
            scrollController: widget.scrollController,
            theme: widget.theme,
            delegates: widget.delegates,
            padding: const EdgeInsets.all(20.0),
          ),
    );
  }
}
