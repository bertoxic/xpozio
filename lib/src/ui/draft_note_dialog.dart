import 'package:flutter/material.dart';

import '../core/draft_note.dart';
import '../core/report_export.dart';
import '../core/types.dart';
import 'controller.dart';
import 'design.dart';
import 'report_reader.dart';

class DraftRefinementDialog extends StatefulWidget {
  const DraftRefinementDialog({
    super.key,
    required this.draft,
    required this.provider,
    this.instruction = '',
  });

  final Artifact draft;
  final ProviderConfig provider;
  final String instruction;

  @override
  State<DraftRefinementDialog> createState() => _DraftRefinementDialogState();
}

class _DraftRefinementDialogState extends State<DraftRefinementDialog> {
  late final _instruction = TextEditingController(text: widget.instruction);

  @override
  void dispose() {
    _instruction.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remote = !widget.provider.local;
    return AlertDialog(
      title: const Text('Refine into note'),
      scrollable: true,
      content: SizedBox(
        width: 550,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.draft.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 7),
            Text(
              'Xpozio will organize related findings, combine repeated points, and write a note in the background. Review, edit, export, or save the result from this run.',
              style: TextStyle(color: context.palette.muted),
            ),
            if (remote) ...[
              const SizedBox(height: 8),
              Text(
                'Generating sends this draft and your instructions to ${widget.provider.base.host}.',
                style: TextStyle(color: context.palette.amber),
              ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _instruction,
              autofocus: true,
              minLines: 2,
              maxLines: 4,
              maxLength: maxNoteInstructionChars,
              decoration: const InputDecoration(
                labelText: 'Editing instructions (optional)',
                hintText: 'Keep the source links and put next steps first.',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _instruction.text.trim()),
          child: Text(remote ? 'Share and generate' : 'Generate note'),
        ),
      ],
    );
  }
}

enum DraftNoteAction { saved, changeInstructions }

class DraftNoteDialog extends StatefulWidget {
  const DraftNoteDialog({
    super.key,
    required this.control,
    required this.runId,
    required this.draft,
    required this.note,
    required this.onLink,
    required this.onExport,
  });

  final Controller control;
  final String runId;
  final Artifact draft;
  final RefinedDraft note;
  final ValueChanged<String?> onLink;
  final Future<void> Function(Artifact, ReportFormat) onExport;

  @override
  State<DraftNoteDialog> createState() => _DraftNoteDialogState();
}

class _DraftNoteDialogState extends State<DraftNoteDialog> {
  late final _title = TextEditingController(text: widget.note.title);
  late final _content = TextEditingController(text: widget.note.content);
  String? _error;
  bool _editing = false;

  @override
  void dispose() {
    _title.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    try {
      widget.control.store.saveMemory(
        title: _title.text,
        content: _content.text,
        origin: 'Refined draft · Run ${widget.runId}',
      );
      Navigator.pop(context, DraftNoteAction.saved);
    } catch (error) {
      setState(() => _error = readableError(error));
    }
  }

  Future<void> _export(ReportFormat format) async {
    try {
      final title = requiredText(
        {'title': _title.text},
        'title',
        max: maxMemoryTitleChars,
      );
      final content = requiredText(
        {'content': _content.text},
        'content',
        max: _content.text.length,
        multiline: true,
      );
      await widget.onExport(
        Artifact.create(
          title,
          '# $title\n\n$content',
          OutputKind.markdown,
          widget.draft.evidence,
        ),
        format,
      );
    } catch (error) {
      if (mounted) setState(() => _error = readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) => ReportReader(
    label: 'Review note',
    title: _title.text,
    content: _content.text,
    onLink: widget.onLink,
    closeTooltip: 'Close note',
    actions: [
      HintIconButton(
        tooltip: _editing ? 'Preview note' : 'Edit note',
        onPressed: () => setState(() {
          _editing = !_editing;
          _error = null;
        }),
        icon: Icon(_editing ? Icons.visibility_outlined : Icons.edit_outlined),
      ),
    ],
    notice:
        _error != null ||
            widget.note.retainedSections > 0 ||
            widget.note.reviewIssue != null
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.note.retainedSections > 0)
                Text(
                  'Some findings kept their original wording. Review those passages for overlaps before saving.',
                  style: TextStyle(color: context.palette.amber),
                ),
              if (widget.note.reviewIssue case final issue?)
                Text(
                  'Review suggestion\n$issue',
                  style: TextStyle(color: context.palette.amber),
                ),
              if (_error case final error?)
                Text(error, style: TextStyle(color: context.palette.red)),
            ],
          )
        : null,
    editor: _editing
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('refined-note-title'),
                controller: _title,
                maxLength: maxMemoryTitleChars,
                decoration: const InputDecoration(labelText: 'Title'),
              ),
              TextField(
                key: const ValueKey('refined-note-content'),
                controller: _content,
                minLines: 6,
                maxLines: 12,
                decoration: const InputDecoration(labelText: 'Note (Markdown)'),
              ),
            ],
          )
        : null,
    footer: Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton(
          onPressed: () =>
              Navigator.pop(context, DraftNoteAction.changeInstructions),
          child: const Text('Refine into note'),
        ),
        PopupMenuButton<ReportFormat>(
          tooltip: 'Export refined draft',
          onSelected: _export,
          itemBuilder: (_) => [
            for (final format in ReportFormat.values)
              PopupMenuItem(value: format, child: Text(format.label)),
          ],
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text('Export report'),
          ),
        ),
        FilledButton(onPressed: _save, child: const Text('Save to Memory')),
      ],
    ),
  );
}
