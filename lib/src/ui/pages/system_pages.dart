import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/providers.dart';
import '../../core/tools.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';

class ModelsPage extends StatelessWidget {
  const ModelsPage({super.key, required this.control, required this.message});
  final Controller control;
  final ValueChanged<String> message;

  @override
  Widget build(BuildContext context) {
    final config = control.provider;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle(
          'Models',
          'Discover available models and tune routing for your machine.',
          action: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: control.discovering ? null : control.discover,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('Discover models'),
              ),
              FilledButton.icon(
                onPressed: () => _configure(context),
                icon: const Icon(Icons.settings_outlined, size: 17),
                label: const Text('Configure provider'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.hub_outlined,
                    color: context.palette.accent,
                    size: 21,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      config.kind.label,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  StatusTag(
                    config.local ? 'Loopback' : 'Remote',
                    config.local ? context.palette.mint : context.palette.amber,
                  ),
                ],
              ),
              const SizedBox(height: 7),
              SelectableText(
                config.base.toString(),
                style: TextStyle(color: context.palette.muted),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 9,
                runSpacing: 8,
                children: [
                  StatusTag(
                    config.profile.label,
                    context.palette.accent,
                    dot: false,
                  ),
                  StatusTag(
                    config.model.isEmpty ? 'Automatic routing' : config.model,
                    context.palette.muted,
                    dot: false,
                  ),
                ],
              ),
              if (config.kind == ProviderKind.ollama) ...[
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tune_outlined),
                  title: const Text('Default context window'),
                  subtitle: Text(
                    '${config.contextTokens ?? config.defaultContextTokens} tokens · '
                    '${config.contextTokens == null ? 'Routing profile default' : 'Custom default'}',
                  ),
                  trailing: TextButton(
                    onPressed: () => _contextSettings(context),
                    child: const Text('Change'),
                  ),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Allow worker model fallback'),
                subtitle: const Text(
                  'Let a run switch worker models after errors. Changes apply when a run starts or resumes.',
                ),
                value: control.store.workerModelFallbackEnabled,
                onChanged: (value) {
                  control.store.setWorkerModelFallback(value);
                  control.update();
                },
              ),
              if (control.discovering)
                const Padding(
                  padding: EdgeInsets.only(top: 14),
                  child: LinearProgressIndicator(minHeight: 3),
                ),
              if (control.providerError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    control.providerError!,
                    style: TextStyle(color: context.palette.amber),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Discovered models',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 9),
              if (control.models.isEmpty)
                const EmptyView(
                  icon: Icons.memory_outlined,
                  title: 'No models discovered',
                  detail:
                      'Start a local model server or configure a compatible provider, then run discovery.',
                ),
              for (final model in control.models)
                _ModelTile(
                  model: model,
                  selected: model.id == config.model,
                  lastInference: control.agent.inferenceTimes[model.id],
                  contextTokens: config.kind == ProviderKind.ollama
                      ? OllamaProvider(config).contextFor(model)
                      : null,
                  customContext: config.modelContextTokens.containsKey(
                    model.id,
                  ),
                  onContext: config.kind == ProviderKind.ollama
                      ? () => _contextSettings(context, model: model)
                      : null,
                  onSelect: () {
                    control.saveModelSettings(
                      ProviderConfig(
                        endpoint: config.endpoint,
                        kind: config.kind,
                        model: model.id,
                        profile: config.profile,
                        useApiKey: config.useApiKey,
                        contextTokens: config.contextTokens,
                        modelContextTokens: config.modelContextTokens,
                      ),
                    );
                    message('Model selected for new runs.');
                  },
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Hardware(metrics: control.metrics),
      ],
    );
  }

  Future<void> _configure(BuildContext context) async {
    final result = await configureModelProvider(context, control.provider);
    if (result != null && context.mounted) {
      control.saveProvider(result);
      message('Provider saved.');
    }
  }

  Future<void> _contextSettings(
    BuildContext context, {
    ModelInfo? model,
  }) async {
    final config = control.provider;
    final fallback = config.contextTokens ?? config.defaultContextTokens;
    final chosen = await showDialog<(int?,)>(
      context: context,
      builder: (_) => _ModelContextDialog(
        model: model,
        value: model == null
            ? config.contextTokens
            : config.modelContextTokens[model.id],
        fallback: model == null ? config.defaultContextTokens : fallback,
      ),
    );
    if (chosen == null || !context.mounted) return;
    final overrides = {...config.modelContextTokens};
    if (model != null) {
      if (chosen.$1 case final tokens?) {
        overrides[model.id] = tokens;
      } else {
        overrides.remove(model.id);
      }
    }
    control.saveModelSettings(
      ProviderConfig(
        kind: config.kind,
        endpoint: config.endpoint,
        model: config.model,
        profile: config.profile,
        useApiKey: config.useApiKey,
        contextTokens: model == null ? chosen.$1 : config.contextTokens,
        modelContextTokens: overrides,
      ),
    );
    message('Context settings saved.');
  }
}

Future<ProviderConfig?> configureModelProvider(
  BuildContext context,
  ProviderConfig initial,
) => showDialog<ProviderConfig>(
  context: context,
  builder: (_) => _ProviderDialog(initial: initial),
);

class _ModelTile extends StatelessWidget {
  const _ModelTile({
    required this.model,
    required this.selected,
    required this.onSelect,
    required this.customContext,
    this.contextTokens,
    this.onContext,
    this.lastInference,
  });
  final ModelInfo model;
  final bool selected;
  final VoidCallback onSelect;
  final Duration? lastInference;
  final int? contextTokens;
  final bool customContext;
  final VoidCallback? onContext;
  @override
  Widget build(BuildContext context) {
    final embedding =
        model.capabilities.contains('embedding') &&
        !model.capabilities.contains('completion');
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.memory, color: context.palette.accent, size: 20),
          title: Text(model.id),
          subtitle: Text(
            [
              if (model.parameters != null) model.parameters!,
              if (model.quantization != null) model.quantization!,
              if (model.bytes != null) fileSize(model.bytes),
              if (contextTokens != null && !embedding)
                '$contextTokens token window${customContext ? ' · Custom' : ''}',
              if (model.context != null) '${model.context} token limit',
              if (lastInference != null)
                '${(lastInference!.inMilliseconds / 1000).toStringAsFixed(1)} s last response',
              if (model.capabilities.isNotEmpty) model.capabilities.join(', '),
              if (model.capabilities.isEmpty) 'Capabilities unreported',
            ].join(' · '),
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!embedding && onContext != null)
                HintIconButton(
                  onPressed: onContext,
                  tooltip: 'Context settings for ${model.id}',
                  icon: const Icon(Icons.tune_outlined, size: 19),
                ),
              if (embedding)
                StatusTag('Embedding model', context.palette.muted, dot: false)
              else if (selected)
                StatusTag('Selected', context.palette.mint)
              else
                TextButton(onPressed: onSelect, child: const Text('Use model')),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _ModelContextDialog extends StatefulWidget {
  const _ModelContextDialog({this.model, this.value, required this.fallback});

  final ModelInfo? model;
  final int? value;
  final int fallback;

  @override
  State<_ModelContextDialog> createState() => _ModelContextDialogState();
}

class _ModelContextDialogState extends State<_ModelContextDialog> {
  late final _tokens = TextEditingController(text: widget.value?.toString());
  String? _error;

  @override
  void dispose() {
    _tokens.dispose();
    super.dispose();
  }

  void _save() {
    final value = _tokens.text.trim();
    final tokens = int.tryParse(value);
    if (value.isNotEmpty && (tokens == null || tokens < 1)) {
      setState(() => _error = 'Enter a positive whole number.');
      return;
    }
    Navigator.pop(context, (tokens,));
  }

  @override
  Widget build(BuildContext context) {
    final limit = widget.model?.context;
    return AlertDialog(
      title: Text(widget.model?.id ?? 'Default context window'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Larger context windows use more memory.'
              '${limit == null || limit < 1 ? '' : ' This model reports a limit of $limit tokens.'}',
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _tokens,
              autofocus: true,
              keyboardType: TextInputType.number,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _save(),
              decoration: InputDecoration(
                labelText: 'Context window (tokens)',
                hintText: '${widget.fallback} by default',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final preset in [8192, 16384, 32768, 65536])
                  if (limit == null || limit <= 0 || preset <= limit)
                    ActionChip(
                      label: Text('${preset ~/ 1024}K'),
                      onPressed: () => setState(() {
                        _tokens.text = '$preset';
                        _error = null;
                      }),
                    ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, (null as int?,)),
          child: const Text('Use default'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

class _ProviderDialog extends StatefulWidget {
  const _ProviderDialog({required this.initial});
  final ProviderConfig initial;
  @override
  State<_ProviderDialog> createState() => _ProviderDialogState();
}

class _ProviderDialogState extends State<_ProviderDialog> {
  late ProviderKind _kind = widget.initial.kind;
  late Profile _profile = widget.initial.profile;
  late bool _apiKey = widget.initial.useApiKey;
  late final _base = TextEditingController(text: widget.initial.endpoint);
  late final _model = TextEditingController(text: widget.initial.model);
  late final _context = TextEditingController(
    text: widget.initial.contextTokens?.toString(),
  );
  String? _error;
  String? _contextError;

  @override
  void dispose() {
    _base.dispose();
    _model.dispose();
    _context.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Configure model provider'),
    content: SizedBox(
      width: 490,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<ProviderKind>(
              initialValue: _kind,
              decoration: const InputDecoration(labelText: 'Provider'),
              onChanged: (value) {
                if (value == null || value == _kind) return;
                setState(() {
                  _kind = value;
                  _apiKey = false;
                  _model.clear();
                  _base.text = value.defaultEndpoint;
                });
              },
              items: ProviderKind.values
                  .map(
                    (item) =>
                        DropdownMenuItem(value: item, child: Text(item.label)),
                  )
                  .toList(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _base,
              readOnly: _kind.keyVariable != null,
              decoration: InputDecoration(
                labelText: 'API base URL',
                errorText: _error,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _model,
              decoration: InputDecoration(
                labelText: 'Model ID',
                hintText: _kind == ProviderKind.ollama
                    ? 'Leave blank for automatic routing'
                    : 'Enter a chat model ID or select one after discovery',
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<Profile>(
              initialValue: _profile,
              decoration: const InputDecoration(labelText: 'Routing profile'),
              items: Profile.values
                  .map(
                    (item) =>
                        DropdownMenuItem(value: item, child: Text(item.label)),
                  )
                  .toList(),
              onChanged: (value) {
                if (value != null) setState(() => _profile = value);
              },
            ),
            if (_kind == ProviderKind.ollama) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _context,
                keyboardType: TextInputType.number,
                onChanged: (_) {
                  if (_contextError != null) {
                    setState(() => _contextError = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: 'Context window (tokens)',
                  hintText: 'Default for routing profile',
                  helperText: 'Larger context windows use more memory.',
                  errorText: _contextError,
                ),
              ),
            ],
            if (_kind == ProviderKind.compatible)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Use XPOZIO_API_KEY from the app environment',
                ),
                subtitle: const Text(
                  'Saving connects to the endpoint and requests its model list.',
                ),
                value: _apiKey,
                onChanged: (value) => setState(() => _apiKey = value ?? false),
              ),
            if (_kind.keyVariable case final key?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  'Set $key in the app environment before connecting.',
                  style: TextStyle(color: context.palette.muted),
                ),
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
      FilledButton(onPressed: _save, child: const Text('Save and connect')),
    ],
  );

  void _save() {
    final text = _kind == ProviderKind.ollama ? _context.text.trim() : '';
    final tokens = int.tryParse(text);
    if (text.isNotEmpty && (tokens == null || tokens <= 0)) {
      setState(() => _contextError = 'Enter a positive whole number.');
      return;
    }
    try {
      final endpoint = ProviderConfig(kind: _kind, endpoint: _base.text).base;
      final config = ProviderConfig(
        kind: _kind,
        endpoint: _base.text,
        model: _model.text.trim(),
        profile: _profile,
        useApiKey: _apiKey,
        contextTokens: tokens,
        modelContextTokens:
            _kind == widget.initial.kind && endpoint == widget.initial.base
            ? widget.initial.modelContextTokens
            : const {},
      );
      config.toJson();
      Navigator.pop(context, config);
    } catch (error) {
      setState(() => _error = readableError(error));
    }
  }
}

class _Hardware extends StatelessWidget {
  const _Hardware({required this.metrics});
  final Json metrics;

  @override
  Widget build(BuildContext context) {
    final load = metrics['cpuLoad'] as double?;
    final processors = metrics['processors'];
    final memory = metrics['memoryTotal'] as int?;
    final free = metrics['memoryFree'] as int?;
    final gpus = (metrics['gpus'] as List? ?? []).whereType<Map>();
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'System resources',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          Wrap(
            runSpacing: 8,
            spacing: 8,
            children: [
              StatusTag(
                processors == null
                    ? 'CPU unavailable'
                    : '$processors logical processors${load == null ? '' : ' · ${(load * 100).round()}% CPU'}',
                context.palette.accent,
                dot: false,
              ),
              StatusTag(
                memory == null
                    ? 'RAM unavailable'
                    : '${fileSize(free)} available of ${fileSize(memory)} RAM',
                context.palette.accent,
                dot: false,
              ),
              for (final gpu in gpus)
                StatusTag(
                  '${gpu['name']} · ${fileSize(gpu['dedicated'] as int?)} dedicated',
                  context.palette.accent,
                  dot: false,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class DesktopPage extends StatefulWidget {
  const DesktopPage({super.key, required this.control, required this.message});
  final Controller control;
  final ValueChanged<String> message;
  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

Future<InstalledApp?> chooseInstalledApp(
  BuildContext context,
  List<InstalledApp> apps,
) => showDialog<InstalledApp>(
  context: context,
  builder: (context) {
    var search = '';
    return StatefulBuilder(
      builder: (context, setState) {
        final matches = apps
            .where(
              (app) => app.label.toLowerCase().contains(search.toLowerCase()),
            )
            .toList();
        return AlertDialog(
          title: const Text('Installed apps'),
          content: SizedBox(
            width: 480,
            height: 360,
            child: Column(
              children: [
                TextField(
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Find an app'),
                  onChanged: (value) => setState(() => search = value.trim()),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: matches.isEmpty
                      ? const Center(child: Text('No matching Windows apps.'))
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (context, index) {
                            final app = matches[index];
                            final ambiguous =
                                (index > 0 &&
                                    matches[index - 1].label.toLowerCase() ==
                                        app.label.toLowerCase()) ||
                                (index + 1 < matches.length &&
                                    matches[index + 1].label.toLowerCase() ==
                                        app.label.toLowerCase());
                            return ListTile(
                              leading: const Icon(Icons.open_in_new, size: 18),
                              title: Text(app.label),
                              subtitle: ambiguous ? Text(app.id) : null,
                              onTap: () => Navigator.pop(context, app),
                            );
                          },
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
          ],
        );
      },
    );
  },
);

class _DesktopPageState extends State<DesktopPage> {
  Uint8List? _image;
  DateTime? _captured;
  List<Json> _windows = [];
  List<Json>? _controls;
  int? _chosen;
  bool _busy = false;

  Future<void> _perform(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() => _perform(() async {
    final windows = await widget.control.windows();
    if (!mounted) return;
    setState(() {
      _windows = windows;
      if (!windows.any((window) => window['id'] == _chosen)) _chosen = null;
      _controls = null;
    });
  });

  Future<void> _capture() => _perform(() async {
    final image = await widget.control.capture();
    if (!mounted) return;
    setState(() {
      _image = image;
      _captured = DateTime.now();
    });
  });

  Future<void> _saveControls() async {
    final window = _windows.where((item) => item['id'] == _chosen).firstOrNull;
    if (window == null || _controls == null) return;
    final title = window['title'] as String;
    final labels = _controls!
        .map(
          (item) => [
            item['type'],
            item['name'],
            if (item['enabled'] != true) '(disabled)',
          ].whereType<String>().where((part) => part.isNotEmpty).join(' '),
        )
        .where((line) => line.isNotEmpty);
    final captured = redact(labels.join('\n'));
    if (captured.trim().isEmpty) return;
    final ready = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Save accessible control labels?'),
        content: SizedBox(
          width: 460,
          height: 260,
          child: SingleChildScrollView(child: SelectableText(captured)),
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
    if (!mounted || ready != true) return;
    try {
      widget.control.store.addSource(
        title: title,
        origin: 'Windows UI Automation',
        kind: 'desktop',
        content: captured,
      );
      widget.control.update();
      widget.message('Desktop observation saved to Sources.');
    } catch (error) {
      widget.message(readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageTitle(
        'Desktop view',
        'Inspect Windows applications and capture the current monitor.',
        action: FilledButton.icon(
          onPressed: _busy ? null : _capture,
          icon: const Icon(Icons.screenshot_monitor_outlined, size: 17),
          label: const Text('Capture monitor'),
        ),
      ),
      const SizedBox(height: 20),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Monitor snapshot',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (_captured != null)
                  Text(
                    timeLabel(context, _captured!),
                    style: TextStyle(color: context.palette.muted),
                  ),
                if (_image != null)
                  HintIconButton(
                    tooltip: 'Clear snapshot',
                    onPressed: () => setState(() {
                      _image = null;
                      _captured = null;
                    }),
                    icon: const Icon(Icons.close, size: 17),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(minHeight: 170, maxHeight: 420),
              decoration: BoxDecoration(
                color: context.palette.canvas,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: context.palette.border),
              ),
              child: _image == null
                  ? const Center(
                      child: EmptyView(
                        icon: Icons.monitor_outlined,
                        title: 'No snapshot captured',
                        detail:
                            'Capture the monitor containing this window. The preview stays in this session.',
                      ),
                    )
                  : Image.memory(
                      _image!,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const Center(
                        child: Text('The captured image could not be decoded.'),
                      ),
                    ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Desktop applications',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _refresh,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('List windows'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_windows.isEmpty)
              Text(
                'List open windows to inspect their accessible controls.',
                style: TextStyle(color: context.palette.muted),
              )
            else ...[
              DropdownButton<int>(
                value: _chosen,
                isExpanded: true,
                hint: const Text('Select a window'),
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _chosen = value;
                        _controls = null;
                      }),
                items: _windows
                    .map(
                      (window) => DropdownMenuItem(
                        value: window['id'] as int,
                        child: Text(
                          window['title'] as String,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy || _chosen == null
                          ? null
                          : () => _perform(() async {
                              final controls = await widget.control.inspect(
                                _chosen!,
                              );
                              if (mounted) setState(() => _controls = controls);
                            }),
                      icon: const Icon(Icons.accessibility_new, size: 17),
                      label: const Text('Inspect controls'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy || _chosen == null
                          ? null
                          : () => _perform(() async {
                              final focused = await widget.control.focus(
                                _chosen!,
                              );
                              if (!focused && mounted) {
                                widget.message(
                                  'Windows declined the focus request.',
                                );
                              }
                            }),
                      icon: const Icon(Icons.open_in_new, size: 17),
                      label: const Text('Focus window'),
                    ),
                    if (_controls?.isNotEmpty ?? false)
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _saveControls,
                        icon: const Icon(Icons.save_outlined, size: 17),
                        label: const Text('Save control labels'),
                      ),
                  ],
                ),
              ),
              if (_controls != null) ...[
                const SizedBox(height: 10),
                Text(
                  '${_controls!.length} accessible child controls',
                  style: TextStyle(color: context.palette.muted),
                ),
                for (final item in _controls!)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: StatusTag(
                      item['id'].toString(),
                      context.palette.accent,
                      dot: false,
                    ),
                    title: Text(
                      (item['name'] as String).isEmpty
                          ? 'Unnamed control'
                          : item['name'] as String,
                    ),
                    subtitle: Text('${item['type']} · ${item['bounds']}'),
                    trailing: StatusTag(
                      item['enabled'] == true ? 'Enabled' : 'Disabled',
                      item['enabled'] == true
                          ? context.palette.mint
                          : context.palette.muted,
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    ],
  );
}

class PermissionsPage extends StatelessWidget {
  const PermissionsPage({
    super.key,
    required this.control,
    required this.canWrite,
    required this.budget,
    required this.onWrite,
    required this.onBudget,
  });
  final Controller control;
  final bool canWrite;
  final int budget;
  final ValueChanged<bool> onWrite;
  final ValueChanged<int> onBudget;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PageTitle(
        'Permissions',
        'Set limits for new runs and inspect the available tools.',
      ),
      const SizedBox(height: 20),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Run defaults', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 9),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Allow run deliverables'),
              subtitle: const Text(
                'Allow agents to save Markdown and CSV inside the workspace. Exports use the Save dialog.',
              ),
              value: canWrite,
              onChanged: onWrite,
            ),
            const Divider(height: 14),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Action budget'),
              subtitle: const Text('Maximum recorded tool actions per run.'),
              trailing: DropdownButton<int>(
                value: budget,
                items:
                    ({4, 8, 12, 16, 20, 24, 32, 48, 64, budget}.toList()
                          ..sort())
                        .map(
                          (n) => DropdownMenuItem(value: n, child: Text('$n')),
                        )
                        .toList(),
                onChanged: (value) {
                  if (value != null) onBudget(value);
                },
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Tool registry',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            for (final tool in [
              planTool,
              ...browseTools,
              readPublicResultTool,
              calculatorTool,
              browserLinkTool,
              notepadTool,
              paintTool,
              explorerTool,
              markdownTool,
              tableTool,
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.extension_outlined,
                  size: 19,
                  color: context.palette.accent,
                ),
                title: Text(tool.id),
                subtitle: Text(tool.description),
                trailing: StatusTag(
                  tool.permission,
                  context.palette.muted,
                  dot: false,
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Data access', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 7),
            const Text(
              'Runs receive selected sources and observations from explicitly allowed tools. Monitor previews stay in memory. Remote inference requires per-run consent.',
            ),
            const SizedBox(height: 8),
            SelectableText(
              control.store.directory.path,
              style: TextStyle(color: context.palette.muted),
            ),
          ],
        ),
      ),
    ],
  );
}
