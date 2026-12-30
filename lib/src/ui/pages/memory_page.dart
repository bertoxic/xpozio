import 'package:flutter/material.dart';

import '../../core/memory.dart';
import '../../core/transport.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';
import 'library_pages.dart';

class MemoryPage extends StatefulWidget {
  const MemoryPage({super.key, required this.control, required this.message});
  final Controller control;
  final ValueChanged<String> message;

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  final _search = TextEditingController();
  List<MemoryNote> _notes = [];
  StopSignal? _operation;
  String? _status;

  MemoryLibrary get _library =>
      MemoryLibrary(widget.control.store, widget.control.provider);

  @override
  void initState() {
    super.initState();
    _notes = _library.entries;
  }

  @override
  void dispose() {
    _operation?.stop();
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(StopSignal) work) async {
    if (_operation != null) return;
    final signal = StopSignal();
    setState(() => _operation = signal);
    try {
      await work(signal);
    } on Interrupted {
      return;
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    } finally {
      if (mounted) setState(() => _operation = null);
    }
  }

  Future<void> _find(StopSignal signal) async {
    final query = _search.text.trim();
    final result = await _library.recall(query, signal, limit: 1000);
    if (!mounted) return;
    _notes = result.notes;
    _status = query.isEmpty
        ? null
        : result.semantic
        ? 'Semantic and keyword results'
        : 'Keyword results';
  }

  Future<void> _edit([MemoryNote? saved]) async {
    final result = await showDialog<(String, String, String)>(
      context: context,
      builder: (_) => _MemoryEditor(saved),
    );
    if (result == null || !mounted) return;
    await _run((signal) async {
      final (title, content, origin) = result;
      final id = widget.control.store.saveMemory(
        id: saved?.id,
        title: title,
        content: content,
        origin: origin,
      );
      _notes = _library.entries;
      final entry = _notes.firstWhere((item) => item.id == id);
      _search.clear();
      _status = 'Memory saved.';
      try {
        await _library.index(entry, signal);
        if (mounted) {
          _notes = _library.entries;
          _status = 'Memory indexed locally.';
        }
      } on RequestFailure catch (error) {
        if (mounted) {
          _status =
              'Memory saved for keyword search. ${error.message} Install all-minilm:22m in Ollama to index it.';
        }
      }
    });
  }

  Future<void> _delete(MemoryNote note) async {
    final confirmed = await confirmDelete(
      context,
      'Delete memory note?',
      'Remove the note and its search index. Previously added source snapshots stay in Sources.',
    );
    if (!confirmed || !mounted) return;
    widget.control.store.deleteMemory(note.id);
    await _run(_find);
  }

  void _copy(MemoryNote note) {
    try {
      _library.addToSources(note);
      widget.control.update();
      widget.message('Memory copied to Sources.');
    } catch (error) {
      widget.message(readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageTitle(
        'Memory',
        'Save reusable context and find it again by meaning.',
        action: FilledButton.icon(
          onPressed: _operation == null ? _edit : null,
          icon: const Icon(Icons.add),
          label: const Text('New memory'),
        ),
      ),
      const SizedBox(height: 18),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _search,
                    maxLength: 300,
                    onSubmitted: (_) => _run(_find),
                    decoration: const InputDecoration(
                      labelText: 'Search memory',
                      counterText: '',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _operation == null ? () => _run(_find) : null,
                  child: const Text('Search'),
                ),
                if (_operation != null)
                  TextButton(
                    onPressed: () => _operation!.stop(),
                    child: const Text('Stop'),
                  ),
              ],
            ),
            if (_operation != null) const LinearProgressIndicator(),
            if (_status case final status?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(status),
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      if (_notes.isEmpty)
        const Panel(
          child: EmptyView(
            icon: Icons.psychology_outlined,
            title: 'No memory notes found',
            detail: 'Save a note or try a different search.',
          ),
        ),
      for (final note in _notes) ...[
        Panel(
          child: ExpansionTile(
            key: ValueKey(note.id),
            tilePadding: EdgeInsets.zero,
            title: Text(note.title),
            subtitle: Text(
              '${note.origin} · ${note.embedding == null ? 'Keyword only' : 'Indexed'}',
            ),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(note.content),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => _copy(note),
                    child: const Text('Add to Sources'),
                  ),
                  TextButton(
                    onPressed: _operation == null ? () => _edit(note) : null,
                    child: const Text('Edit'),
                  ),
                  if (note.embedding == null)
                    TextButton(
                      onPressed: _operation == null
                          ? () => _run((signal) async {
                              await _library.index(note, signal);
                              await _find(signal);
                            })
                          : null,
                      child: const Text('Index locally'),
                    ),
                  TextButton(
                    onPressed: _operation == null ? () => _delete(note) : null,
                    child: const Text('Delete'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    ],
  );
}

class _MemoryEditor extends StatefulWidget {
  const _MemoryEditor(this.note);
  final MemoryNote? note;
  @override
  State<_MemoryEditor> createState() => _MemoryEditorState();
}

class _MemoryEditorState extends State<_MemoryEditor> {
  late final TextEditingController _name = TextEditingController(
    text: widget.note?.title,
  );
  late final TextEditingController _content = TextEditingController(
    text: widget.note?.content,
  );
  late final TextEditingController _origin = TextEditingController(
    text: widget.note?.origin ?? 'Operator note',
  );

  @override
  void dispose() {
    _name.dispose();
    _content.dispose();
    _origin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.note == null ? 'New memory' : 'Edit memory'),
    content: SizedBox(
      width: 520,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: maxMemoryTitleChars,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            TextField(
              controller: _origin,
              maxLength: 180,
              decoration: const InputDecoration(labelText: 'Origin'),
            ),
            TextField(
              controller: _content,
              minLines: 4,
              maxLines: 8,
              maxLength: maxMemoryContentChars,
              decoration: const InputDecoration(labelText: 'Note'),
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
        onPressed: () =>
            Navigator.pop(context, (_name.text, _content.text, _origin.text)),
        child: const Text('Save memory'),
      ),
    ],
  );
}
