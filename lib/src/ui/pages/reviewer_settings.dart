import 'package:flutter/material.dart';

import '../../core/providers.dart';
import '../../core/transport.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';
import 'system_pages.dart';

typedef CheckpointReviewerChoice = ({
  ReviewerConfig reviewer,
  int extraActions,
});

Future<CheckpointReviewerChoice?> chooseCheckpointReviewer(
  BuildContext context,
  Controller control,
  RunRecord run,
) => showDialog<CheckpointReviewerChoice>(
  context: context,
  builder: (dialog) => AlertDialog(
    title: const Text('Review this checkpoint'),
    content: SizedBox(
      width: 560,
      child: SingleChildScrollView(
        child: ReviewerSettingsPage(
          control: control,
          message: (_) {},
          recoveryRun: run,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(dialog),
        child: const Text('Cancel'),
      ),
    ],
  ),
);

class ReviewerSettingsPage extends StatefulWidget {
  const ReviewerSettingsPage({
    super.key,
    required this.control,
    required this.message,
    this.recoveryRun,
    this.selectedRunId,
  });

  final Controller control;
  final ValueChanged<String> message;
  final RunRecord? recoveryRun;
  final String? selectedRunId;

  @override
  State<ReviewerSettingsPage> createState() => _ReviewerSettingsPageState();
}

class _ReviewerSettingsPageState extends State<ReviewerSettingsPage> {
  late final ReviewerConfig? _saved =
      widget.recoveryRun?.spec.reviewer ?? widget.control.store.reviewerConfig;
  late bool _enabled = _saved != null;
  late ProviderConfig _provider =
      _saved?.provider ?? const ProviderConfig(profile: Profile.lightweight);
  late int _revisions = _saved?.revisions ?? 3;
  late int _minutes = _saved?.minutes ?? 30;
  int get _remaining => widget.recoveryRun == null
      ? 0
      : widget.recoveryRun!.spec.stepLimit - widget.recoveryRun!.step;
  late int _extraActions = _remaining > 0 ? 0 : 8;
  List<ModelInfo> _models = const [];
  StopSignal? _discovery;
  String? _status;

  Future<void> _save() async {
    try {
      final reviewer = ReviewerConfig(
        provider: _provider,
        revisions: _revisions,
        minutes: _minutes,
      );
      if (widget.recoveryRun != null) {
        reviewer.toJson();
        Navigator.pop(context, (
          reviewer: reviewer,
          extraActions: _extraActions,
        ));
        return;
      }
      final store = widget.control.store;
      final configuration = _enabled ? reviewer : null;
      configuration?.toJson();
      String? approvedRun;
      if (configuration?.provider.local == false) {
        final activeRunId = widget.control.agent.activeId;
        final existing = [widget.selectedRunId, activeRunId]
            .whereType<String>()
            .map(store.run)
            .whereType<RunRecord>()
            .where(
              (run) =>
                  store.canUpdateRunReviewer(run) &&
                  store.reviewerApprovalRequired(run, reviewer),
            )
            .firstOrNull;
        if (existing != null) {
          final approved = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('Share this run with the new reviewer?'),
              content: Text(
                'The new reviewer at ${reviewer.provider.base.host} can receive the objective, previous replies, source excerpts, and draft for “${clip(existing.spec.objective, 180)}”.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('Keep current reviewer for this run'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('Share and apply'),
                ),
              ],
            ),
          );
          if (!mounted || approved == null) return;
          if (approved) approvedRun = existing.id;
        }
      }
      final result = widget.control.agent.saveReviewerSettings(
        configuration,
        approvedRun: approvedRun,
      );
      widget.message(
        [
          'Reviewer settings saved.',
          if (result.updated > 0)
            '${result.updated} existing ${result.updated == 1 ? 'run updated' : 'runs updated'}.',
          if (result.approvalNeeded > 0)
            '${result.approvalNeeded} ${result.approvalNeeded == 1 ? 'run needs' : 'runs need'} approval for the new remote reviewer.',
        ].join(' '),
      );
    } catch (error) {
      setState(() => _status = readableError(error));
    }
  }

  Future<void> _configure() async {
    final provider = await configureModelProvider(context, _provider);
    if (!mounted || provider == null) return;
    setState(() {
      _provider = provider;
      _models = const [];
      _status = null;
    });
    if (provider.local) await _discover();
  }

  Future<void> _discover() async {
    final signal = StopSignal();
    setState(() {
      _discovery = signal;
      _status = null;
    });
    try {
      final rows = await providerFor(_provider).discover(signal: signal);
      if (!mounted) return;
      _models = rows
          .where(
            (model) =>
                model.capabilities.isEmpty ||
                model.capabilities.contains('completion'),
          )
          .toList();
      if (_models.isEmpty) _status = 'No reviewer chat models were found.';
    } catch (error) {
      if (mounted) _status = readableError(error);
    } finally {
      if (mounted) setState(() => _discovery = null);
    }
  }

  void _selectModel(String? model) {
    if (model == null) return;
    setState(
      () => _provider = ProviderConfig(
        kind: _provider.kind,
        endpoint: _provider.endpoint,
        model: model,
        profile: _provider.profile,
        useApiKey: _provider.useApiKey,
        contextTokens: _provider.contextTokens,
        modelContextTokens: _provider.modelContextTokens,
      ),
    );
  }

  @override
  void dispose() {
    _discovery?.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final busy = _discovery != null;
    final recoveryRun = widget.recoveryRun;
    final modelIds = {
      if (_provider.kind == ProviderKind.ollama) '',
      if (_provider.model.isNotEmpty) _provider.model,
      ..._models.map((model) => model.id),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (recoveryRun == null) ...[
          const PageTitle(
            'Reviewer settings',
            'Check each recorded step and refine drafts before a run finishes.',
          ),
          const SizedBox(height: 16),
        ],
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (recoveryRun != null)
                Text(
                  'Continue from step ${recoveryRun.step} with the saved work and permissions. These settings apply to this run.',
                )
              else
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Enable reviewer'),
                  subtitle: const Text(
                    'Applies to new runs and existing runs that can continue. A new remote reviewer needs approval for each existing run.',
                  ),
                  value: _enabled,
                  onChanged: busy
                      ? null
                      : (value) => setState(() => _enabled = value),
                ),
              if (_enabled || recoveryRun != null) ...[
                const Divider(height: 24),
                Text(
                  _provider.kind.label,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                SelectableText(
                  _provider.base.toString(),
                  style: TextStyle(color: context.palette.muted),
                ),
                if (!_provider.local)
                  Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'Interactive runs ask before sending excerpts and drafts to this reviewer.',
                      style: TextStyle(color: context.palette.muted),
                    ),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: busy ? null : _configure,
                      child: const Text('Configure reviewer provider'),
                    ),
                    OutlinedButton(
                      onPressed: busy ? null : _discover,
                      child: const Text('Discover reviewer models'),
                    ),
                  ],
                ),
                const SizedBox(height: 13),
                if (modelIds.isNotEmpty)
                  DropdownButtonFormField<String>(
                    key: ValueKey(_provider.model),
                    initialValue: modelIds.contains(_provider.model)
                        ? _provider.model
                        : null,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Reviewer model',
                    ),
                    items: modelIds
                        .map(
                          (id) => DropdownMenuItem(
                            value: id,
                            child: Text(
                              id.isEmpty ? 'Choose automatically' : id,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: busy ? null : _selectModel,
                  ),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Draft revisions'),
                  trailing: DropdownButton<int>(
                    value: _revisions,
                    onChanged: (value) =>
                        setState(() => _revisions = value ?? _revisions),
                    items: [1, 2, 3, 4, 5]
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text('$value'),
                          ),
                        )
                        .toList(),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Run time limit'),
                  trailing: DropdownButton<int>(
                    value: _minutes,
                    onChanged: (value) =>
                        setState(() => _minutes = value ?? _minutes),
                    items: [15, 30, 60, 120]
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text('$value min'),
                          ),
                        )
                        .toList(),
                  ),
                ),
                if (recoveryRun != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Additional tool actions'),
                    subtitle: Text(
                      _remaining > 0
                          ? '$_remaining actions remain in the original budget.'
                          : 'This run used its action budget.',
                    ),
                    trailing: DropdownButton<int>(
                      value: _extraActions,
                      items: [if (_remaining > 0) 0, 4, 8, 16, 32]
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text(value == 0 ? 'None' : '+$value'),
                            ),
                          )
                          .toList(),
                      onChanged: (value) => setState(
                        () => _extraActions = value ?? _extraActions,
                      ),
                    ),
                  ),
              ],
              if (busy) const LinearProgressIndicator(minHeight: 3),
              if (_status case final status?)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(status),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: busy ? null : _save,
                  child: Text(
                    recoveryRun == null
                        ? 'Save reviewer settings'
                        : 'Review and continue',
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
