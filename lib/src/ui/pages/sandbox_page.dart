import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/code_sandbox.dart';
import '../../core/providers.dart';
import '../../core/transport.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';

class SandboxPage extends StatefulWidget {
  const SandboxPage({
    super.key,
    required this.control,
    required this.message,
    this.objective = '',
  });
  final Controller control;
  final ValueChanged<String> message;
  final String objective;

  @override
  State<SandboxPage> createState() => _SandboxPageState();
}

class _SandboxPageState extends State<SandboxPage> {
  final _sandbox = CodeSandbox();
  late final TextEditingController _goal = TextEditingController(
    text: widget.objective,
  );
  final _source = TextEditingController();
  StopSignal? _signal;
  String? _activity, _error;
  ({int status, String output, String errors})? _result;

  @override
  void dispose() {
    _signal?.stop();
    widget.control.setInteractiveActivity(null);
    _goal.dispose();
    _source.dispose();
    super.dispose();
  }

  Future<void> _perform(
    String title,
    Future<void> Function(StopSignal) run,
  ) async {
    if (_signal != null) return;
    final signal = _signal = StopSignal();
    setState(() {
      _activity = title;
      _error = null;
    });
    widget.control.setInteractiveActivity(title, signal);
    try {
      await run(signal);
    } on Interrupted {
      if (mounted) _error = 'The operation stopped.';
    } catch (error) {
      if (mounted) _error = readableError(error);
    } finally {
      if (mounted) {
        setState(() {
          _signal = null;
          _activity = null;
        });
        widget.control.setInteractiveActivity(null);
      }
    }
  }

  Future<void> _draft() => _perform('Drafting Python with local Ollama', (
    signal,
  ) async {
    final objective = redact(
      requiredText(
        {'objective': _goal.text},
        'objective',
        max: 2000,
        multiline: true,
      ),
    );
    final current = widget.control.provider;
    final config = current.kind == ProviderKind.ollama && current.local
        ? current
        : const ProviderConfig();
    final provider = OllamaProvider(config);
    final models = ModelRouter().route(
      config,
      await provider.discover(signal: signal),
    );
    if (models.isEmpty) {
      throw const FormatException('Install a chat model in local Ollama.');
    }
    final reply = await provider.decide(
      model: models.first,
      system:
          'Write a short, self-contained Python script for a benign computation or data transformation. '
          'Use only standard library and supplied literals, with results printed to stdout. '
          'The operator reviews the script before execution. No network, credentials, external files, '
          'system administration, offensive security, or destructive operations. '
          'If unsupported, leave python empty and indicate why.',
      input: objective,
      schema: const {
        'type': 'object',
        'additionalProperties': false,
        'required': ['python', 'reason'],
        'properties': {
          'python': {'type': 'string'},
          'reason': {'type': 'string'},
        },
      },
      signal: signal,
      maxOutputTokens: 1400,
    );
    signal.check();
    if (!mounted) return;
    final data = object(jsonDecode(reply.output));
    final script = data['python'] as String? ?? '';
    if (script.trim().isEmpty) {
      throw FormatException(
        requiredText(data, 'reason', max: 500, multiline: true),
      );
    }
    _result = null;
    _source.text = script;
  });

  Future<void> _execute() =>
      _perform('Running approved Python in Docker', (signal) async {
        final source = _source.text;
        setState(() => _result = null);
        final result = await _sandbox.run(source, signal);
        if (mounted) _result = result;
      });

  void _saveOutput(String output) {
    try {
      widget.control.store.addSource(
        title: 'Python sandbox output',
        origin: 'Local isolated code run',
        kind: 'sandbox',
        content: output,
      );
      widget.control.update();
      widget.message('Sandbox output added to Sources.');
    } catch (error) {
      widget.message(readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _signal != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTitle(
          'Code sandbox',
          'Draft and run Python in a local Docker container.',
        ),
        const SizedBox(height: 18),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _goal,
                enabled: !busy,
                minLines: 2,
                maxLines: 4,
                maxLength: 2000,
                decoration: const InputDecoration(
                  labelText: 'What should the script do?',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  onPressed: busy ? null : _draft,
                  child: const Text('Draft with local AI'),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _source,
                enabled: !busy,
                minLines: 9,
                maxLines: 20,
                keyboardType: TextInputType.multiline,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: 32000,
                style: const TextStyle(fontFamily: 'Consolas', fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'Python source',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'The container uses the official Python image, an isolated network, and temporary storage.',
                style: TextStyle(color: context.palette.muted),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: busy ? null : _execute,
                    child: const Text('Approve and run'),
                  ),
                  if (busy)
                    TextButton(
                      onPressed: () => _signal?.stop(),
                      child: const Text('Stop'),
                    ),
                ],
              ),
              if (_activity case final activity?) ...[
                const SizedBox(height: 10),
                Text(activity),
                const LinearProgressIndicator(),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 9),
                Text(error, style: TextStyle(color: context.palette.amber)),
              ],
            ],
          ),
        ),
        if (_result case final result?) ...[
          const SizedBox(height: 14),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Exit code ${result.status}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (result.output.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SelectableText(result.output),
                ],
                if (result.errors.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    result.errors,
                    style: TextStyle(color: context.palette.amber),
                  ),
                ],
                if (result.status == 0 && result.output.trim().isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => _saveOutput(result.output),
                      child: const Text('Add output to Sources'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
