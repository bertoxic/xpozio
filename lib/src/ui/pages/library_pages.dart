import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/repository_snapshot.dart';
import '../../core/sources.dart';
import '../../core/transport.dart';
import '../../core/types.dart';
import '../../core/workflow_inputs.dart';
import '../controller.dart';
import '../design.dart';

Future<(ResearchRequest?, bool)?> chooseWebResearch(
  BuildContext context, {
  ResearchRequest? suggested,
  bool startingRun = false,
}) => showDialog<(ResearchRequest?, bool)>(
  context: context,
  builder: (_) =>
      _WebResearchDialog(suggested: suggested, startingRun: startingRun),
);

class _WebResearchDialog extends StatefulWidget {
  const _WebResearchDialog({this.suggested, required this.startingRun});

  final ResearchRequest? suggested;
  final bool startingRun;

  @override
  State<_WebResearchDialog> createState() => _WebResearchDialogState();
}

class _WebResearchDialogState extends State<_WebResearchDialog> {
  late ResearchKind _kind = widget.suggested?.kind ?? ResearchKind.web;
  late final _input = TextEditingController(text: widget.suggested?.input);
  late bool _followPages = widget.suggested?.followPages ?? true;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _approve() {
    try {
      final research = validateResearch(
        ResearchRequest(_kind, _input.text, followPages: _followPages),
      );
      Navigator.pop(context, (research, true));
    } catch (error) {
      setState(() => _error = readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final browser = _kind == ResearchKind.browser;
    final page = _kind == ResearchKind.page || browser;
    return AlertDialog(
      title: const Text('Web research'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButton<ResearchKind>(
              value: _kind,
              isExpanded: true,
              items: ResearchKind.values
                  .map(
                    (kind) =>
                        DropdownMenuItem(value: kind, child: Text(kind.label)),
                  )
                  .toList(),
              onChanged: (kind) {
                if (kind != null) {
                  setState(() {
                    _kind = kind;
                    _error = null;
                  });
                }
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _input,
              autofocus: true,
              maxLength: page ? 2048 : 160,
              decoration: InputDecoration(
                labelText: page ? 'Public HTTPS URL' : 'Search terms',
                errorText: _error,
                errorMaxLines: 3,
                counterText: '',
              ),
              onSubmitted: (_) => _approve(),
            ),
            const SizedBox(height: 10),
            Text(
              browser
                  ? 'Xpozio will open a visible browser window and may follow up to four links on the same site.'
                  : page
                  ? 'Xpozio will retrieve text from this website.'
                  : 'Xpozio sends these terms to your configured search provider or to its built-in providers.',
              style: TextStyle(color: context.palette.muted),
            ),
            if (!page)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Read publisher pages from search results'),
                subtitle: const Text(
                  'Use the page text to check facts and add detail.',
                ),
                value: _followPages,
                onChanged: (value) =>
                    setState(() => _followPages = value == true),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, (null, false)),
          child: const Text('Skip web research'),
        ),
        FilledButton(
          onPressed: _approve,
          child: Text(
            widget.startingRun ? 'Research and run' : 'Use for this run',
          ),
        ),
      ],
    );
  }
}

Future<String?> addNewsSource(BuildContext context, Controller control) =>
    showDialog<String>(
      context: context,
      builder: (_) => _NewsSourceDialog(control: control),
    );

class _NewsSourceDialog extends StatefulWidget {
  const _NewsSourceDialog({required this.control});

  final Controller control;

  @override
  State<_NewsSourceDialog> createState() => _NewsSourceDialogState();
}

class _NewsSourceDialogState extends State<_NewsSourceDialog> {
  final _query = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final input = await findNews(_query.text);
      if (!mounted) return;
      final id = widget.control.store.addSource(
        title: input.title,
        origin: input.origin,
        kind: input.kind,
        content: input.content,
      );
      widget.control.update();
      Navigator.pop(context, id);
    } catch (error) {
      if (mounted) setState(() => _error = readableError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Find recent news'),
    content: SizedBox(
      width: 470,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Search terms are sent to Bing News. Headlines, snippets, and publisher links from the last seven days are saved as a source.',
            style: TextStyle(color: context.palette.muted),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _query,
            autofocus: true,
            enabled: !_busy,
            maxLength: 160,
            decoration: InputDecoration(
              labelText: 'Search terms',
              hintText: 'e.g. NASA lunar missions',
              counterText: '',
              errorText: _error,
              errorMaxLines: 3,
            ),
            onSubmitted: (_) => _search(),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(minHeight: 3),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      FilledButton(
        onPressed: _busy ? null : _search,
        child: const Text('Search and save'),
      ),
    ],
  );
}

Future<bool> consentToProvider(
  BuildContext context,
  ProviderConfig provider, {
  ReviewerConfig? reviewer,
}) async {
  final hosts = {
    if (!provider.local) provider.base.host,
    if (reviewer?.provider.local == false) reviewer!.provider.base.host,
  };
  return await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Share with the model provider?'),
          content: SizedBox(
            width: 430,
            child: Text(
              'This run sends the objective, relevant source excerpts, and work in progress to ${hosts.join(' and ')}.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Share and run'),
            ),
          ],
        ),
      ) ??
      false;
}

Future<Set<String>?> chooseSources(
  BuildContext context,
  List<Source> sources,
  Set<String> initial,
) {
  final staged = initial.intersection(
    sources.map((source) => source.id).toSet(),
  );
  return showDialog<Set<String>>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Select source access'),
        content: SizedBox(
          width: 435,
          height: 320,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${staged.length} of 12 selected',
                style: TextStyle(color: context.palette.muted),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: sources.isEmpty
                    ? const Center(
                        child: Text('Add a source in the library first.'),
                      )
                    : ListView(
                        children: [
                          for (final source in sources)
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                source.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                source.origin,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              value: staged.contains(source.id),
                              onChanged:
                                  staged.length < 12 ||
                                      staged.contains(source.id)
                                  ? (value) => setState(() {
                                      if (value == true) {
                                        staged.add(source.id);
                                      } else {
                                        staged.remove(source.id);
                                      }
                                    })
                                  : null,
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, staged),
            child: const Text('Apply scope'),
          ),
        ],
      ),
    ),
  );
}

Future<bool> confirmDelete(
  BuildContext context,
  String title,
  String detail,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: SizedBox(width: 400, child: Text(detail)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    ) ??
    false;

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, required this.control, required this.message});
  final Controller control;
  final ValueChanged<String> message;
  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  String _filter = '';
  final _selected = <String>{};
  bool _busy = false;
  StopSignal? _downloadSignal;

  @override
  void dispose() {
    _downloadSignal?.stop();
    super.dispose();
  }

  Future<void> _download() async {
    var value = '';
    final address = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Download a public file'),
        content: SizedBox(
          width: 470,
          child: TextField(
            autofocus: true,
            keyboardType: TextInputType.url,
            maxLength: 2048,
            onChanged: (text) => value = text,
            onSubmitted: (text) => Navigator.pop(context, text),
            decoration: const InputDecoration(
              labelText: 'Direct HTTPS URL',
              helperText: 'Up to 16 MB',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, value),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    if (!mounted || address == null) return;
    final signal = _downloadSignal = StopSignal();
    setState(() => _busy = true);
    try {
      final file = await downloadPublicFile(address, signal);
      if (!mounted) return;
      final location = await getSaveLocation(suggestedName: file.name);
      if (!mounted || location == null) return;
      signal.check();
      await XFile.fromData(file.bytes).saveTo(location.path);
      if (mounted) widget.message('Downloaded ${file.bytes.length} bytes.');
    } on Interrupted {
      return;
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    } finally {
      _downloadSignal = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add(SourceInput input) async {
    widget.control.store.addSource(
      title: input.title,
      origin: input.origin,
      kind: input.kind,
      content: input.content,
    );
    widget.control.update();
  }

  Future<void> _import() async {
    setState(() => _busy = true);
    try {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Text and code files',
            extensions: sourceExtensions,
          ),
        ],
      );
      var added = 0;
      final failures = <String>[];
      for (final file in files.take(30)) {
        try {
          final source = await readLocalSource(file.name, file.openRead());
          if (!mounted) return;
          await _add(source);
          added++;
        } catch (_) {
          failures.add(file.name);
        }
      }
      if (!mounted || files.isEmpty) return;
      final skipped = files.length > 30
          ? ' The first 30 files were processed.'
          : '';
      widget.message(
        '$added sources saved.${failures.isEmpty ? '' : ' Could not import ${failures.take(3).join(', ')}.'}$skipped',
      );
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importRepository() async {
    setState(() => _busy = true);
    try {
      final folder = await getDirectoryPath(
        confirmButtonText: 'Choose project folder',
      );
      if (folder == null || !mounted) return;
      final signal = _downloadSignal = StopSignal();
      final snapshot = await captureRepository(folder, signal);
      if (!mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Import repository snapshot'),
          content: SizedBox(
            width: 510,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${snapshot.paths.length} paths found. The snapshot contains up to 24 file excerpts and a file list.',
                  ),
                  const SizedBox(height: 10),
                  SelectableText(snapshot.paths.take(25).join('\n')),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Save to Sources'),
            ),
          ],
        ),
      );
      if (!mounted || approved != true) return;
      await _add(snapshot.source);
      if (mounted) widget.message('Repository snapshot saved to Sources.');
    } on Interrupted {
      return;
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    } finally {
      _downloadSignal = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _web() async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => WebSourceDialog(control: widget.control),
    );
    if (mounted && result != null) widget.message('Saved $result to Sources.');
  }

  Future<void> _note() async {
    final result = await showDialog<SourceInput>(
      context: context,
      builder: (_) => const _NoteDialog(),
    );
    if (result == null || !mounted) return;
    try {
      await _add(result);
      if (mounted) widget.message('Note saved.');
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final sources = widget.control.sources;
    final selected = sources
        .where((source) => _selected.contains(source.id))
        .toList();
    final canDelete = widget.control.agent.activeId == null;
    final entries = sources
        .where(
          (source) => '${source.title} ${source.origin}'.toLowerCase().contains(
            _filter,
          ),
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle(
          'Sources',
          'Manage the files, pages, and notes available for a run.',
          action: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _note,
                icon: const Icon(Icons.note_add_outlined, size: 17),
                label: const Text('New note'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _web,
                icon: const Icon(Icons.language, size: 17),
                label: const Text('Capture page'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _download,
                icon: const Icon(Icons.download_outlined, size: 17),
                label: const Text('Download file'),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        final id = await addNewsSource(context, widget.control);
                        if (mounted && id != null) {
                          widget.message('News results saved to Sources.');
                        }
                      },
                icon: const Icon(Icons.newspaper_outlined, size: 17),
                label: const Text('Find news'),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : _import,
                icon: const Icon(Icons.upload_file, size: 17),
                label: const Text('Import files'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _importRepository,
                icon: const Icon(Icons.folder_copy_outlined, size: 17),
                label: const Text('Import repository'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                onChanged: (value) =>
                    setState(() => _filter = value.trim().toLowerCase()),
                decoration: const InputDecoration(
                  hintText: 'Filter sources by title or origin',
                  prefixIcon: Icon(Icons.search, size: 18),
                ),
              ),
              const SizedBox(height: 10),
              if (entries.isNotEmpty || selected.isNotEmpty)
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton(
                      onPressed:
                          entries.any(
                            (source) => !_selected.contains(source.id),
                          )
                          ? () => setState(
                              () => _selected.addAll(
                                entries.map((source) => source.id),
                              ),
                            )
                          : null,
                      child: Text(
                        _filter.isEmpty ? 'Select all' : 'Select all shown',
                      ),
                    ),
                    if (selected.isNotEmpty) ...[
                      TextButton(
                        onPressed: () => setState(_selected.clear),
                        child: const Text('Clear selection'),
                      ),
                      OutlinedButton.icon(
                        onPressed: canDelete ? () => _delete(selected) : null,
                        icon: const Icon(Icons.delete_outline, size: 18),
                        label: Text('Delete selected (${selected.length})'),
                      ),
                    ],
                  ],
                ),
              if (entries.isEmpty)
                EmptyView(
                  icon: Icons.snippet_folder_outlined,
                  title: _filter.isEmpty
                      ? 'No sources saved'
                      : 'No matching sources',
                  detail: _filter.isEmpty
                      ? 'Import text files, capture a public page, or save a note.'
                      : 'Try a different title or origin.',
                ),
              for (final source in entries) ...[
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 3),
                  leading: ControlHint(
                    message: 'Select ${source.title}',
                    child: Checkbox(
                      value: _selected.contains(source.id),
                      onChanged: (value) => setState(() {
                        if (value == true) {
                          _selected.add(source.id);
                        } else {
                          _selected.remove(source.id);
                        }
                      }),
                    ),
                  ),
                  title: Text(
                    source.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${source.origin} · ${source.length} characters',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => _preview(source),
                  trailing: HintIconButton(
                    tooltip: 'Delete source',
                    onPressed: canDelete ? () => _delete([source]) : null,
                    icon: const Icon(Icons.delete_outline, size: 18),
                  ),
                ),
                const Divider(height: 1),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _preview(Source source) async {
    final content = widget.control.store.sourceText(source.id);
    if (content == null) return;
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(source.title),
        content: SizedBox(
          width: 650,
          height: 390,
          child: SingleChildScrollView(
            child: SelectableText(
              clip(content, 24000),
              style: const TextStyle(height: 1.55),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _delete(List<Source> sources) async {
    final controller = widget.control;
    final count = sources.length;
    final confirmed = await confirmDelete(
      context,
      count == 1 ? 'Delete source?' : 'Delete $count sources?',
      '${count == 1 ? 'Delete “${sources.single.title}”' : 'Delete the $count selected sources'}. '
      'This also clears cached observations from affected runs and cancels queued or paused runs that use these sources. Saved reports and summaries stay in run history.',
    );
    if (!mounted || !confirmed) return;
    if (controller.agent.activeId != null) {
      widget.message('Pause the current run before removing a source.');
      return;
    }
    final ids = sources.map((source) => source.id).toList();
    try {
      final removed = controller.store.deleteSources(ids);
      setState(() => _selected.removeAll(ids));
      controller.update();
      widget.message(
        removed == 1 ? 'Deleted 1 source.' : 'Deleted $removed sources.',
      );
    } catch (error) {
      widget.message(readableError(error));
    }
  }
}

class WebSourceDialog extends StatefulWidget {
  const WebSourceDialog({super.key, required this.control});
  final Controller control;
  @override
  State<WebSourceDialog> createState() => _WebSourceDialogState();
}

class _WebSourceDialogState extends State<WebSourceDialog> {
  final _url = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _action({required bool browser}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (browser) {
        await widget.control.browse(_url.text);
      } else {
        final source = await capturePage(
          _url.text,
          services: widget.control.store.webServices,
        );
        if (!mounted) return;
        widget.control.store.addSource(
          title: source.title,
          origin: source.origin,
          kind: source.kind,
          content: source.content,
        );
        widget.control.update();
        Navigator.of(context).pop(source.title);
      }
    } catch (error) {
      if (mounted) setState(() => _error = readableError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Capture a public page'),
    content: SizedBox(
      width: 490,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Fetch the text from a public HTTPS page and add it to your source library.',
            style: TextStyle(color: context.palette.muted),
          ),
          const SizedBox(height: 13),
          TextField(
            controller: _url,
            autofocus: true,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText: 'Page URL',
              hintText: 'https://example.com',
              errorText: _error,
              errorMaxLines: 3,
            ),
            onSubmitted: (_) {
              if (!_busy) _action(browser: false);
            },
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      OutlinedButton(
        onPressed: _busy ? null : () => _action(browser: true),
        child: const Text('Open in browser'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _action(browser: false),
        child: const Text('Capture text'),
      ),
    ],
  );
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog();
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final _title = TextEditingController();
  final _note = TextEditingController();
  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('New source note'),
    content: SizedBox(
      width: 505,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _title,
            autofocus: true,
            maxLength: 100,
            decoration: const InputDecoration(
              labelText: 'Title',
              counterText: '',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _note,
            minLines: 4,
            maxLines: 8,
            maxLength: 180000,
            decoration: const InputDecoration(
              labelText: 'Source text',
              counterText: '',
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
        onPressed: () {
          if (_title.text.trim().isEmpty || _note.text.trim().isEmpty) return;
          Navigator.pop(
            context,
            SourceInput(
              _title.text.trim(),
              'Operator note',
              'note',
              _note.text,
            ),
          );
        },
        child: const Text('Save note'),
      ),
    ],
  );
}

class WorkflowsPage extends StatelessWidget {
  const WorkflowsPage({
    super.key,
    required this.control,
    required this.message,
    required this.viewRun,
  });
  final Controller control;
  final ValueChanged<String> message;
  final ValueChanged<String> viewRun;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageTitle(
        'Workflows',
        'Reuse objectives and schedule local runs while Xpozio is open.',
        action: FilledButton.icon(
          onPressed: () => editWorkflow(context, control, message),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('New workflow'),
        ),
      ),
      const SizedBox(height: 20),
      if (control.workflows.isEmpty)
        const Panel(
          child: EmptyView(
            icon: Icons.account_tree_outlined,
            title: 'No workflows yet',
            detail:
                'Create a workflow or save the objective from a completed run.',
          ),
        )
      else
        for (final workflow in control.workflows) ...[
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.account_tree_outlined,
                      size: 19,
                      color: context.palette.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        workflow.name,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    if (workflow.due != null)
                      StatusTag('Scheduled', context.palette.mint),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  workflow.spec.objective,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  '${workflow.spec.output.label} · ${workflow.spec.sourceIds.length} sources'
                  ' · ${workflow.spec.priority.label} priority'
                  '${workflowInputs(workflow.spec.objective).isEmpty ? '' : ' · Requires inputs'}'
                  '${workflow.due == null ? '' : ' · Next ${dateLabel(context, workflow.due!)}'}'
                  '${workflow.everyMinutes == 0 ? '' : ' · Every ${workflow.everyMinutes} min'}',
                  style: TextStyle(color: context.palette.muted),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () => _run(context, workflow),
                      icon: const Icon(Icons.play_arrow_outlined, size: 17),
                      label: const Text('Run workflow'),
                    ),
                    OutlinedButton.icon(
                      onPressed:
                          workflow.spec.provider.local &&
                              workflow.spec.reviewer?.provider.local != false &&
                              workflowInputs(workflow.spec.objective).isEmpty
                          ? () => _schedule(context, workflow)
                          : null,
                      icon: const Icon(Icons.schedule, size: 16),
                      label: Text(
                        workflow.due == null ? 'Schedule' : 'Edit schedule',
                      ),
                    ),
                    OutlinedButton(
                      onPressed: () => editWorkflow(
                        context,
                        control,
                        message,
                        workflow: workflow,
                      ),
                      child: const Text('Edit'),
                    ),
                    OutlinedButton(
                      onPressed: () => _history(context, workflow),
                      child: const Text('Revision history'),
                    ),
                    if (workflow.due != null)
                      TextButton(
                        onPressed: () {
                          control.store.setSchedule(workflow, null, 0);
                          control.update();
                        },
                        child: const Text('Remove schedule'),
                      ),
                    HintIconButton(
                      onPressed: () => _delete(context, workflow),
                      tooltip: 'Delete workflow',
                      icon: const Icon(Icons.delete_outline, size: 18),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
    ],
  );

  Future<void> _run(BuildContext context, Workflow workflow) async {
    try {
      final names = workflowInputs(workflow.spec.objective);
      final inputs = names.isEmpty
          ? <String, String>{}
          : await showDialog<Map<String, String>>(
              context: context,
              builder: (context) =>
                  _WorkflowInputsDialog(workflow: workflow, names: names),
            );
      if (!context.mounted || inputs == null) return;
      final provider = workflow.spec.provider;
      final reviewer = workflow.spec.reviewer ?? control.store.reviewerConfig;
      final share = !provider.local || reviewer?.provider.local == false;
      if (share &&
          !await consentToProvider(context, provider, reviewer: reviewer)) {
        return;
      }
      if (!context.mounted) return;
      viewRun(
        control.agent.runWorkflow(
          workflow,
          share: share,
          reviewer: reviewer,
          inputs: inputs,
        ),
      );
    } catch (error) {
      if (context.mounted) message(readableError(error));
    }
  }

  Future<void> _history(BuildContext context, Workflow workflow) async {
    final history = control.store.workflowHistory(workflow.id);
    final restore = await showDialog<WorkflowRevision>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${workflow.name} revisions'),
        content: SizedBox(
          width: 560,
          height: 380,
          child: ListView.builder(
            itemCount: history.length,
            itemBuilder: (context, index) {
              final revision = history[index];
              final spec = revision.spec;
              return ExpansionTile(
                title: Text(
                  'Version ${revision.number}${index == 0 ? ' · Current' : ''}',
                ),
                subtitle: Text(dateLabel(context, revision.saved)),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    revision.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  SelectableText(spec.objective),
                  const SizedBox(height: 6),
                  Text(
                    '${spec.provider.kind.label} · ${spec.output.label} · ${spec.priority.label} priority',
                  ),
                  Text(
                    '${spec.sourceIds.length} sources · ${spec.maxSteps} actions',
                  ),
                  if (index > 0)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => Navigator.pop(context, revision),
                        child: const Text('Restore this version'),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (restore == null || !context.mounted) return;
    if (workflow.due != null) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore this version?'),
          content: const Text(
            'Restoring creates a new revision and clears the current schedule.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (confirm != true || !context.mounted) return;
    }
    try {
      control.store.saveWorkflow(restore.name, restore.spec, id: workflow.id);
      control.update();
      message('Version ${restore.number} restored as a new revision.');
    } catch (error) {
      message(readableError(error));
    }
  }

  Future<void> _delete(BuildContext context, Workflow workflow) async {
    if (!await confirmDelete(
      context,
      'Delete workflow?',
      'Delete this preset and its schedule. Previous runs stay in history.',
    )) {
      return;
    }
    if (!context.mounted) return;
    control.store.deleteWorkflow(workflow.id);
    control.update();
  }

  Future<void> _schedule(BuildContext context, Workflow workflow) async {
    final result = await showDialog<(int, int)>(
      context: context,
      builder: (_) => _ScheduleDialog(workflow.everyMinutes),
    );
    if (result == null || !context.mounted) return;
    final (delay, interval) = result;
    try {
      control.store.setSchedule(
        workflow,
        DateTime.now().add(Duration(minutes: delay)),
        interval,
      );
      control.update();
      control.agent.wake();
      message('Schedule saved.');
    } catch (error) {
      message(readableError(error));
    }
  }
}

class _WorkflowInputsDialog extends StatefulWidget {
  const _WorkflowInputsDialog({required this.workflow, required this.names});
  final Workflow workflow;
  final List<String> names;

  @override
  State<_WorkflowInputsDialog> createState() => _WorkflowInputsDialogState();
}

class _WorkflowInputsDialogState extends State<_WorkflowInputsDialog> {
  final _values = <String, String>{};
  String? _error;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Run ${widget.workflow.name}'),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, name) in widget.names.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: TextField(
                  autofocus: index == 0,
                  maxLength: 240,
                  onChanged: (value) => _values[name] = value,
                  decoration: InputDecoration(
                    labelText: name.replaceAll('_', ' '),
                    counterText: '',
                  ),
                ),
              ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          try {
            bindWorkflowInputs(widget.workflow.spec.objective, _values);
            Navigator.pop(context, _values);
          } on FormatException catch (error) {
            setState(() => _error = error.message);
          }
        },
        child: const Text('Queue run'),
      ),
    ],
  );
}

Future<void> editWorkflow(
  BuildContext context,
  Controller control,
  ValueChanged<String> message, {
  Workflow? workflow,
  RunSpec? seed,
}) async {
  final result = await showDialog<(String, RunSpec)>(
    context: context,
    builder: (_) =>
        _WorkflowDialog(control: control, workflow: workflow, seed: seed),
  );
  if (result == null || !context.mounted) return;
  final (name, spec) = result;
  try {
    control.store.saveWorkflow(name, spec, id: workflow?.id);
    control.update();
    message('Workflow saved.');
  } catch (error) {
    message(readableError(error));
  }
}

class _WorkflowDialog extends StatefulWidget {
  const _WorkflowDialog({required this.control, this.workflow, this.seed});
  final Controller control;
  final Workflow? workflow;
  final RunSpec? seed;
  @override
  State<_WorkflowDialog> createState() => _WorkflowDialogState();
}

class _WorkflowDialogState extends State<_WorkflowDialog> {
  late final TextEditingController _name;
  late final TextEditingController _objective;
  late Set<String> _scope;
  late OutputKind _output;
  late RunPriority _priority;
  late final ProviderConfig _provider;
  late final int _steps;
  late final bool _canWrite;
  late final bool _webDisabled;
  String? _error;

  @override
  void initState() {
    super.initState();
    final spec = widget.workflow?.spec ?? widget.seed;
    _name = TextEditingController(text: widget.workflow?.name);
    _objective = TextEditingController(text: spec?.objective);
    _scope = spec?.sourceIds.toSet() ?? {};
    _output = spec?.output ?? OutputKind.markdown;
    _priority = spec?.priority ?? RunPriority.normal;
    _provider = spec?.provider ?? widget.control.provider;
    _steps = spec?.maxSteps ?? 12;
    _canWrite = spec?.canWrite ?? true;
    _webDisabled = spec?.webDisabled ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _objective.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.workflow == null ? 'Save workflow' : 'Edit workflow'),
    content: SizedBox(
      width: 500,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 100,
              decoration: InputDecoration(
                labelText: 'Workflow name',
                counterText: '',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _objective,
              minLines: 3,
              maxLines: 6,
              maxLength: 3000,
              decoration: const InputDecoration(
                labelText: 'Objective',
                counterText: '',
                helperText:
                    'Use {{input:topic}} to ask for a value when the workflow runs.',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () async {
                    final scope = await chooseSources(
                      context,
                      widget.control.sources,
                      _scope,
                    );
                    if (scope != null && mounted) {
                      setState(() => _scope = scope);
                    }
                  },
                  child: Text('${_scope.length} sources'),
                ),
                DropdownButton<OutputKind>(
                  value: _output,
                  onChanged: _canWrite
                      ? (value) {
                          if (value != null) setState(() => _output = value);
                        }
                      : null,
                  items: OutputKind.values
                      .map(
                        (kind) => DropdownMenuItem(
                          value: kind,
                          child: Text(kind.label),
                        ),
                      )
                      .toList(),
                ),
                DropdownButton<RunPriority>(
                  value: _priority,
                  onChanged: (value) {
                    if (value != null) setState(() => _priority = value);
                  },
                  items: [
                    for (final item in RunPriority.values)
                      DropdownMenuItem(
                        value: item,
                        child: Text('${item.label} priority'),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${_provider.kind.label} · $_steps actions',
              style: TextStyle(color: context.palette.muted),
            ),
            if (widget.workflow?.due != null)
              Text(
                'Saving this edit clears the current schedule.',
                style: TextStyle(color: context.palette.amber),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (_name.text.trim().isEmpty || _objective.text.trim().isEmpty) {
            setState(() => _error = 'Enter a name and an objective.');
            return;
          }
          try {
            validateWorkflowInputs(_objective.text);
          } on FormatException catch (error) {
            setState(() => _error = error.message);
            return;
          }
          final existing = widget.control.sources
              .map((source) => source.id)
              .toSet();
          if (!_scope.every(existing.contains)) {
            setState(
              () => _error = 'Update the scope to remove deleted sources.',
            );
            return;
          }
          Navigator.pop(context, (
            _name.text.trim(),
            RunSpec(
              objective: _objective.text,
              sourceIds: _scope.toList(),
              output: _output,
              provider: _provider,
              maxSteps: _steps,
              canWrite: _canWrite,
              webDisabled: _webDisabled,
              priority: _priority,
            ),
          ));
        },
        child: const Text('Save workflow'),
      ),
    ],
  );
}

class _ScheduleDialog extends StatefulWidget {
  const _ScheduleDialog(this.interval);
  final int interval;
  @override
  State<_ScheduleDialog> createState() => _ScheduleDialogState();
}

class _ScheduleDialogState extends State<_ScheduleDialog> {
  final _delay = TextEditingController(text: '5');
  late final _interval = TextEditingController(text: '${widget.interval}');
  String? _error;
  @override
  void dispose() {
    _delay.dispose();
    _interval.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Schedule workflow'),
    content: SizedBox(
      width: 370,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Xpozio must be open to run scheduled objectives. Missed occurrences are combined into one run.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _delay,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'First run in minutes',
              errorText: _error,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _interval,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Repeat every (minutes)',
              helperText: 'Use 0 for a single run, or at least 15 to repeat.',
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
        onPressed: () {
          final delay = int.tryParse(_delay.text.trim());
          final interval = int.tryParse(_interval.text.trim());
          if (delay == null ||
              delay < 0 ||
              delay > 525600 ||
              interval == null ||
              interval > 525600 ||
              (interval != 0 && interval < 15)) {
            setState(
              () => _error = 'Enter valid numbers of minutes, up to one year.',
            );
            return;
          }
          Navigator.pop(context, (delay, interval));
        },
        child: const Text('Save schedule'),
      ),
    ],
  );
}
