import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../core/report_markdown.dart';
import 'design.dart';

class ReportReader extends StatelessWidget {
  const ReportReader({
    super.key,
    required this.label,
    required this.title,
    required this.content,
    required this.onLink,
    this.closeTooltip = 'Close report',
    this.actions = const [],
    this.notice,
    this.editor,
    this.footer,
  });

  final String label;
  final String title;
  final String content;
  final ValueChanged<String?> onLink;
  final String closeTooltip;
  final List<Widget> actions;
  final Widget? notice;
  final Widget? editor;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
    child: SizedBox(
      width: 865,
      height: MediaQuery.sizeOf(context).height * .88,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(color: context.palette.muted),
                  ),
                ),
                ...actions,
                HintIconButton(
                  tooltip: closeTooltip,
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(26, 24, 26, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 685),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (notice case final banner?) ...[
                        banner,
                        const SizedBox(height: 16),
                      ],
                      if (editor case final fields?)
                        fields
                      else ...[
                        SelectableText(
                          title,
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                        const SizedBox(height: 19),
                        ReportMarkdown(
                          content: reportPreview(title, content),
                          onLink: onLink,
                          reader: true,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (footer case final controls?) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
              child: controls,
            ),
          ],
        ],
      ),
    ),
  );
}

class ReportMarkdown extends StatelessWidget {
  const ReportMarkdown({
    super.key,
    required this.content,
    required this.onLink,
    this.reader = false,
  });

  final String content;
  final ValueChanged<String?> onLink;
  final bool reader;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final markdown = MarkdownBody(
      data: content,
      extensionSet: reportMarkdown,
      onTapLink: (_, href, _) => onLink(href),
      imageBuilder: (_, title, alt) => Text(
        alt ?? title ?? 'Image',
        style: TextStyle(
          color: context.palette.muted,
          fontStyle: FontStyle.italic,
        ),
      ),
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: theme.textTheme.bodyMedium?.copyWith(
          fontSize: reader ? 15 : 13,
          height: 1.55,
        ),
        a: TextStyle(
          color: context.palette.accent,
          decoration: TextDecoration.underline,
          decorationColor: context.palette.accent,
        ),
        h1: theme.textTheme.titleLarge,
        h2: theme.textTheme.titleLarge?.copyWith(fontSize: reader ? 21 : 16),
        h3: theme.textTheme.titleMedium,
        h2Padding: const EdgeInsets.only(top: 8),
        blockSpacing: reader ? 13 : 9,
        listIndent: 19,
        blockquotePadding: const EdgeInsets.symmetric(
          vertical: 7,
          horizontal: 12,
        ),
        blockquoteDecoration: BoxDecoration(
          color: context.palette.raised,
          border: Border(
            left: BorderSide(color: context.palette.accent, width: 2),
          ),
        ),
        code: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 12,
          color: context.palette.mint,
        ),
        tableCellsPadding: const EdgeInsets.symmetric(
          horizontal: 8,
          vertical: 6,
        ),
      ),
    );
    if (!isWindowsUi) return SelectionArea(child: markdown);
    // Keep a single readable node while Markdown blocks, links and selection
    // change. Flutter's Windows bridge can fail when those nodes reparent.
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: reportPlainText(content),
      child: SelectionArea(contextMenuBuilder: null, child: markdown),
    );
  }
}
