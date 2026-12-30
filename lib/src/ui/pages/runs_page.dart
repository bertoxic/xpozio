import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/report_export.dart';
import '../../core/report_markdown.dart';
import '../../core/research_draft.dart';
import '../../core/job_collection.dart';
import '../../core/run_summary.dart';
import '../../core/tools.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';
import '../draft_note_dialog.dart';
import 'library_pages.dart';
import '../report_reader.dart';
import 'reviewer_settings.dart';

class _RunQuestionPanel extends StatefulWidget {
  const _RunQuestionPanel({
    required super.key,
    required this.question,
    required this.links,
    required this.onReply,
    required this.onOpenApplication,
    required this.onReplaceApplication,
  });

  final RunQuestion question;
  final List<({String title, String url})> links;
  final ValueChanged<String> onReply;
  final VoidCallback onOpenApplication;
  final VoidCallback onReplaceApplication;

  @override
  State<_RunQuestionPanel> createState() => _RunQuestionPanelState();
}

class _RunQuestionPanelState extends State<_RunQuestionPanel> {
  final _reply = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  void _send() {
    try {
      widget.onReply(_reply.text);
    } catch (error) {
      setState(() => _error = readableError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final question = widget.question;
    final isLink = question.kind == RunQuestionKind.jobLink;
    final oldApplication = question.kind == RunQuestionKind.jobForm;
    final isApplication =
        oldApplication || question.kind == RunQuestionKind.jobBrowser;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.chat_bubble_outline,
                color: context.palette.amber,
                size: 20,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  oldApplication
                      ? 'Application link needs checking'
                      : isApplication
                      ? 'Application browser'
                      : 'Xpozio needs your input',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          SelectableText(
            oldApplication
                ? 'This link was saved before Xpozio checked whether it led to an application.'
                : question.prompt,
          ),
          const SizedBox(height: 12),
          if (isApplication) ...[
            if ((oldApplication ? null : Uri.tryParse(question.target ?? ''))
                case final Uri url)
              SelectableText(
                url.host,
                style: TextStyle(color: context.palette.muted),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: widget.onOpenApplication,
                  icon: const Icon(Icons.open_in_browser, size: 17),
                  label: Text(
                    oldApplication
                        ? 'Check application link'
                        : 'Open application browser',
                  ),
                ),
                if (!oldApplication)
                  TextButton(
                    onPressed: widget.onReplaceApplication,
                    child: const Text('Choose another link'),
                  ),
              ],
            ),
          ] else ...[
            if (widget.links.isNotEmpty)
              ExpansionTile(
                key: PageStorageKey('job-results-${question.id}'),
                tilePadding: EdgeInsets.zero,
                title: const Text('Job search results'),
                children: [
                  for (final link in widget.links.take(12))
                    ListTile(
                      title: Text(link.title),
                      subtitle: Text(
                        link.url,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.arrow_downward, size: 16),
                      onTap: () => setState(() {
                        _reply.text = link.url;
                        _error = null;
                      }),
                    ),
                ],
              ),
            if (question.choices.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final choice in question.choices)
                    ActionChip(
                      label: Text(choice),
                      onPressed: () {
                        setState(() {
                          _reply.text = choice;
                          _error = null;
                        });
                      },
                    ),
                ],
              ),
            if (question.kind == RunQuestionKind.jobSearch)
              Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Search terms go to your configured search provider or the built-in search. Leave out personal details.',
                  style: TextStyle(color: context.palette.muted),
                ),
              ),
            TextField(
              controller: _reply,
              minLines: isLink ? 1 : 2,
              maxLines: isLink ? 1 : 5,
              maxLength: isLink ? 2048 : 3000,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: isLink ? (_) => _send() : null,
              decoration: InputDecoration(
                labelText: isLink ? 'Application URL' : 'Your reply',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _send,
                icon: const Icon(Icons.send_outlined, size: 17),
                label: const Text('Send reply and continue'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class RunsPage extends StatefulWidget {
  const RunsPage({
    super.key,
    required this.control,
    required this.selected,
    required this.onSelect,
    required this.onReuse,
    required this.onOpenApplication,
    required this.onOpenPaint,
    required this.onNew,
    required this.message,
  });
  final Controller control;
  final String? selected;
  final ValueChanged<String> onSelect;
  final ValueChanged<RunSpec> onReuse;
  final void Function(RunRecord, RunQuestion) onOpenApplication;
  final ValueChanged<String> onOpenPaint;
  final VoidCallback onNew;
  final ValueChanged<String> message;

  @override
  State<RunsPage> createState() => _RunsPageState();
}

class _RunsPageState extends State<RunsPage> {
  RunStatus? _filter;
  final _tableAnchor = GlobalKey();
  bool _showLive = true;

  @override
  void didUpdateWidget(RunsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected &&
        widget.selected != null &&
        widget.control.store.run(widget.selected!)?.status != _filter) {
      _filter = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final runs = widget.control.runs
        .where((run) => _filter == null || run.status == _filter)
        .toList();
    final selected =
        runs.where((run) => run.id == widget.selected).firstOrNull ??
        runs.firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle(
          'Runs',
          'Inspect checkpoints, source access, and verified deliverables.',
          action: FilledButton.icon(
            onPressed: widget.onNew,
            icon: const Icon(Icons.add, size: 17),
            label: const Text('New objective'),
          ),
        ),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, bounds) {
            final list = _list(runs, selected);
            if (selected == null) return list;
            final detail = _detail(selected);
            if (bounds.maxWidth < 800) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [list, const SizedBox(height: 14), detail],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 300, child: list),
                const SizedBox(width: 14),
                Expanded(child: detail),
              ],
            );
          },
        ),
        if (selected != null && selected.status.terminal) ...[
          const SizedBox(height: 14),
          _executionSummary(selected, widget.control.store.events(selected.id)),
        ],
      ],
    );
  }

  Widget _executionSummary(RunRecord run, List<RunEvent> events) {
    final store = widget.control.store;
    final seen = store.evidence(run.id);
    final summary = buildExecutionSummary(
      run,
      events,
      store
          .scopedSources(run.id)
          .where((source) => seen.contains(source['id']))
          .map((source) => source['title'] as String),
    );
    return Panel(
      child: ExpansionTile(
        key: PageStorageKey('run-summary-${run.id}'),
        tilePadding: EdgeInsets.zero,
        title: const Text('Execution summary'),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: summary));
                    if (mounted) widget.message('Execution summary copied.');
                  },
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copy summary'),
                ),
                TextButton.icon(
                  onPressed: () {
                    try {
                      store.saveMemory(
                        title: clip(
                          'Run summary · ${run.spec.objective.replaceAll(RegExp(r"\s+"), " ")}',
                          120,
                        ),
                        content: clip(summary, 3600),
                        origin: 'Run ${run.id}',
                      );
                      widget.message('Summary excerpt saved to Memory.');
                    } catch (error) {
                      widget.message(readableError(error));
                    }
                  },
                  icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                  label: const Text('Save excerpt to Memory'),
                ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: _formattedMarkdown(summary),
          ),
        ],
      ),
    );
  }

  Widget _list(List<RunRecord> runs, RunRecord? selected) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Run history',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            Icon(Icons.filter_list, size: 17, color: context.palette.muted),
          ],
        ),
        DropdownButton<RunStatus?>(
          value: _filter,
          isExpanded: true,
          onChanged: (value) => setState(() => _filter = value),
          items: [
            const DropdownMenuItem(value: null, child: Text('All statuses')),
            for (final status in RunStatus.values)
              DropdownMenuItem(value: status, child: Text(status.label)),
          ],
        ),
        if (runs.isEmpty)
          const EmptyView(
            icon: Icons.route_outlined,
            title: 'No runs found',
            detail: 'Start an objective or change the status filter.',
          ),
        if (runs.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 550),
            child: ListView.builder(
              key: const PageStorageKey('run-history-list'),
              primary: false,
              shrinkWrap: true,
              itemCount: runs.length,
              itemBuilder: (context, index) {
                final run = runs[index];
                final active = selected?.id == run.id;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Material(
                    color: active
                        ? context.palette.selected
                        : context.palette.canvas,
                    borderRadius: BorderRadius.circular(8),
                    child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      onTap: () => widget.onSelect(run.id),
                      title: Text(
                        run.spec.objective,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        dateLabel(context, run.created),
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 11,
                        ),
                      ),
                      trailing: ControlHint(
                        message: run.status.label,
                        child: Icon(
                          run.status.hasResult
                              ? Icons.check_circle_outline
                              : Icons.circle,
                          size: run.status.hasResult ? 16 : 9,
                          color: statusColor(context, run.status),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );

  Widget _detail(RunRecord run) {
    final store = widget.control.store;
    final agent = widget.control.agent;
    final needsResearchInputs = agent.canAddResearchInputs(run);
    final events = store.events(run.id);
    final artifact = store.artifact(run.id);
    final answer =
        artifact == null &&
            run.spec.output == OutputKind.answer &&
            run.status.hasResult &&
            run.summary.trim().isNotEmpty
        ? Artifact.create(
            RegExp(
                  r'^#[ \t]+([^\r\n]+)',
                ).firstMatch(run.summary.trimLeft())?[1]?.trim() ??
                clip(
                  run.spec.objective.replaceAll(RegExp(r'\s+'), ' ').trim(),
                  100,
                ),
            run.summary,
            OutputKind.markdown,
            const [],
          )
        : null;
    final sourceCount = store
        .scopedSources(run.id, includeArchived: true)
        .length;
    final jobTarget = jobListingTarget(store, run);
    final preview =
        artifact?.kind == OutputKind.csv || run.status.hasFinalArtifact
        ? artifact
        : workingReport(store, run, base: artifact);
    final provisional = preview != null && artifact == null;
    final paintPath = run.spec.paint
        ? store
              .observations(run.id)
              .where((entry) => entry['action'] == paintTool.id)
              .map(
                (entry) => object(entry['untrusted_result'])['workspace_path'],
              )
              .whereType<String>()
              .lastOrNull
        : null;
    final question = run.status == RunStatus.waitingInput
        ? store.pendingQuestion(run.id)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (paintPath != null) ...[
          Panel(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.palette_outlined,
                color: context.palette.accent,
              ),
              title: const Text('Run image'),
              subtitle: Text(paintPath),
              trailing: TextButton(
                onPressed: () => widget.onOpenPaint(run.id),
                child: const Text('Open in Paint'),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (question != null) ...[
          _RunQuestionPanel(
            key: ValueKey(question.id),
            question: question,
            links: question.kind == RunQuestionKind.jobLink
                ? agent.jobListingOptions(run)
                : const [],
            onReply: (answer) => agent.reply(run.id, question.id, answer),
            onOpenApplication: () => widget.onOpenApplication(run, question),
            onReplaceApplication: () {
              try {
                store.replaceJobLink(run.id, question.id);
                widget.control.update();
              } catch (error) {
                widget.message(readableError(error));
              }
            },
          ),
          const SizedBox(height: 14),
        ],
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: Label('OBJECTIVE')),
                  StatusTag(run.status.label, statusColor(context, run.status)),
                ],
              ),
              const SizedBox(height: 9),
              SelectableText(
                run.spec.objective,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 5,
                children: [
                  StatusTag(
                    run.spec.output.label,
                    context.palette.accent,
                    dot: false,
                  ),
                  if (run.spec.reviewer case final reviewer?)
                    StatusTag(
                      reviewer.provider.model.isEmpty
                          ? 'Reviewer · Automatic'
                          : 'Reviewer · ${clip(reviewer.provider.model, 45)}',
                      context.palette.mint,
                      dot: false,
                    ),
                  if (run.spec.prerequisites.isNotEmpty)
                    StatusTag(
                      '${run.spec.prerequisites.length} prerequisites',
                      context.palette.muted,
                      dot: false,
                    ),
                  StatusTag(
                    sourceCount > run.spec.sourceIds.length
                        ? '$sourceCount sources · ${run.spec.sourceIds.length} active'
                        : '$sourceCount sources',
                    context.palette.muted,
                    dot: false,
                  ),
                  StatusTag(
                    '${run.step} / ${run.spec.stepLimit} actions',
                    context.palette.muted,
                    dot: false,
                  ),
                  if (jobTarget != null)
                    StatusTag(
                      '${savedJobListings(store, run.id).length} / $jobTarget jobs',
                      context.palette.mint,
                      dot: false,
                    ),
                  if (run.model.isNotEmpty)
                    StatusTag(run.model, context.palette.muted, dot: false),
                  if (run.spec.priority != RunPriority.normal)
                    StatusTag(
                      '${run.spec.priority.label} priority',
                      context.palette.muted,
                      dot: false,
                    ),
                  if (run.spec.team)
                    StatusTag('Agent team', context.palette.accent, dot: false),
                ],
              ),
              if (run.status == RunStatus.running) ...[
                const SizedBox(height: 13),
                const LinearProgressIndicator(minHeight: 3),
              ],
              if (run.status == RunStatus.queued &&
                  run.spec.prerequisites.any((id) {
                    final status = store.run(id)?.status;
                    return status?.hasResult != true;
                  })) ...[
                const SizedBox(height: 10),
                Text(
                  'Waiting for prerequisite runs to finish.',
                  style: TextStyle(color: context.palette.muted),
                ),
              ],
              if (answer != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    _exportButton(answer),
                    HintIconButton(
                      tooltip: 'Copy Markdown',
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: answer.body),
                        );
                        if (mounted) widget.message('Answer copied.');
                      },
                      icon: const Icon(Icons.content_copy_outlined, size: 17),
                    ),
                  ],
                ),
              ],
              if (needsResearchInputs || run.summary.isNotEmpty) ...[
                const SizedBox(height: 12),
                if (needsResearchInputs)
                  SelectableText(
                    run.spec.webDisabled
                        ? 'This checkpoint contains a plan. Choose a saved source to continue.'
                        : 'This checkpoint contains a plan and no approved research inputs. Add saved sources or approve web research to continue.',
                    style: TextStyle(color: context.palette.muted),
                  )
                else
                  KeyedSubtree(
                    key: ValueKey('run-summary-${run.id}'),
                    child: _formattedMarkdown(run.summary),
                  ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (run.status == RunStatus.queued ||
                      run.status == RunStatus.paused)
                    PopupMenuButton<RunPriority>(
                      tooltip: 'Change queue priority',
                      initialValue: run.spec.priority,
                      onSelected: (priority) {
                        if (store.setRunPriority(run.id, priority)) {
                          widget.control.update();
                          agent.wake();
                        }
                      },
                      itemBuilder: (_) => [
                        for (final item in RunPriority.values)
                          PopupMenuItem(
                            value: item,
                            child: Text('${item.label} priority'),
                          ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text('${run.spec.priority.label} priority'),
                      ),
                    ),
                  if (run.status == RunStatus.running ||
                      run.status == RunStatus.queued)
                    OutlinedButton.icon(
                      onPressed: () => agent.pause(run.id),
                      icon: const Icon(Icons.pause, size: 17),
                      label: const Text('Pause'),
                    ),
                  if (agent.canResume(run))
                    FilledButton.icon(
                      onPressed: () => agent.resume(run.id),
                      icon: const Icon(Icons.play_arrow, size: 17),
                      label: Text(
                        run.status == RunStatus.paused
                            ? 'Resume'
                            : 'Continue from checkpoint',
                      ),
                    ),
                  if (needsResearchInputs) ...[
                    OutlinedButton.icon(
                      onPressed: () => _addResearchInputs(run, web: false),
                      icon: const Icon(Icons.snippet_folder_outlined, size: 17),
                      label: const Text('Add saved sources'),
                    ),
                    if (!run.spec.webDisabled)
                      FilledButton.icon(
                        onPressed: () => _addResearchInputs(run, web: true),
                        icon: const Icon(Icons.language, size: 17),
                        label: const Text('Approve web research'),
                      ),
                  ],
                  if (agent.canWrapUp(run))
                    FilledButton.tonalIcon(
                      onPressed: () {
                        try {
                          agent.wrapUp(run.id);
                        } catch (error) {
                          widget.message(readableError(error));
                        }
                      },
                      icon: const Icon(Icons.fact_check_outlined, size: 17),
                      label: const Text('Wrap up now'),
                    ),
                  if (store.hasRunData(run))
                    OutlinedButton.icon(
                      onPressed: () => _useRunData(run),
                      icon: const Icon(Icons.turn_right_outlined, size: 17),
                      label: const Text('Use gathered data'),
                    ),
                  if (agent.canReviewCheckpoint(run))
                    OutlinedButton.icon(
                      onPressed: () => _reviewCheckpoint(run),
                      icon: const Icon(Icons.fact_check_outlined, size: 17),
                      label: Text(
                        run.status == RunStatus.saved
                            ? 'Review saved report'
                            : run.spec.reviewer == null
                            ? 'Add reviewer and continue'
                            : 'Change reviewer and continue',
                      ),
                    ),
                  if (agent.canReplyToAnswer(run))
                    FilledButton.icon(
                      onPressed: () {
                        try {
                          agent.reopenForReply(run);
                          if (_filter != null) setState(() => _filter = null);
                        } catch (error) {
                          widget.message(readableError(error));
                        }
                      },
                      icon: const Icon(Icons.reply, size: 17),
                      label: const Text('Reply and continue'),
                    ),
                  if (!run.status.terminal)
                    TextButton(
                      onPressed: () => agent.cancel(run.id),
                      child: const Text('Cancel run'),
                    ),
                  if (run.status.hasFinalArtifact)
                    OutlinedButton.icon(
                      onPressed: () => editWorkflow(
                        context,
                        widget.control,
                        widget.message,
                        seed: run.spec,
                      ),
                      icon: const Icon(Icons.account_tree_outlined, size: 16),
                      label: const Text('Save as workflow'),
                    ),
                  if (preview != null)
                    OutlinedButton.icon(
                      onPressed: () {
                        if (preview.kind == OutputKind.markdown) {
                          _openReport(run.id, preview);
                        } else if (_tableAnchor.currentContext
                            case final report?) {
                          Scrollable.ensureVisible(
                            report,
                            duration: const Duration(milliseconds: 220),
                          );
                        }
                      },
                      icon: const Icon(Icons.description_outlined, size: 16),
                      label: Text(
                        preview.kind == OutputKind.markdown
                            ? provisional
                                  ? 'View draft'
                                  : 'View report'
                            : 'View deliverable',
                      ),
                    ),
                  if (run.status.terminal)
                    OutlinedButton.icon(
                      onPressed: () => widget.onReuse(run.spec),
                      icon: const Icon(Icons.replay, size: 16),
                      label: const Text('Reuse objective'),
                    ),
                  if (run.status.terminal || run.status == RunStatus.paused)
                    HintIconButton(
                      tooltip: 'Delete run',
                      onPressed: () => _delete(run),
                      icon: const Icon(Icons.delete_outline, size: 18),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (widget.control.draftRefinement(run.id) case final refinement?) ...[
          const SizedBox(height: 14),
          _draftRefinementPanel(run, refinement),
        ],
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, bounds) {
            final timeline = _ExecutionTimeline(
              key: ValueKey(run.id),
              events: events,
              item: _event,
              activity: agent.activeId == run.id ? agent.activity : null,
            );
            final live = _liveSession(run, events);
            if (preview == null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (agent.canDirect(run)) ...[
                    Panel(child: _directionBar(run)),
                    const SizedBox(height: 14),
                  ],
                  live,
                  const SizedBox(height: 14),
                  timeline,
                ],
              );
            }
            final report = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview.kind == OutputKind.csv) SizedBox(key: _tableAnchor),
                _artifact(run, preview, provisional: provisional),
                const SizedBox(height: 14),
                live,
              ],
            );
            return bounds.maxWidth >= 740
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 6, child: timeline),
                      const SizedBox(width: 14),
                      Expanded(flex: 5, child: report),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [report, const SizedBox(height: 14), timeline],
                  );
          },
        ),
      ],
    );
  }

  Future<void> _addResearchInputs(RunRecord run, {required bool web}) async {
    ResearchRequest? research;
    Iterable<String> sources = const [];
    if (web) {
      final choice = await chooseWebResearch(context);
      research = choice?.$1;
      if (research == null) return;
    } else {
      final choice = await chooseSources(context, widget.control.sources, {});
      if (choice == null || choice.isEmpty) return;
      sources = choice;
    }
    if (!mounted) return;
    final provider = run.spec.provider;
    final reviewer = run.spec.reviewer;
    final share = !provider.local || reviewer?.provider.local == false;
    if (share &&
        !await consentToProvider(context, provider, reviewer: reviewer)) {
      return;
    }
    if (!mounted) return;
    try {
      widget.control.agent.continueWithResearchInputs(
        run.id,
        sourceIds: sources,
        research: research,
        share: share,
      );
      if (_filter != null) setState(() => _filter = null);
    } catch (error) {
      widget.message(readableError(error));
    }
  }

  Future<void> _useRunData(RunRecord run) async {
    final request = await showDialog<(String, OutputKind)>(
      context: context,
      builder: (_) => _UseRunDataDialog(canWrite: run.spec.canWrite),
    );
    if (!mounted || request == null) return;
    final provider = run.spec.provider;
    final reviewer = run.spec.reviewer;
    final share = !provider.local || reviewer?.provider.local == false;
    if (share &&
        !await consentToProvider(context, provider, reviewer: reviewer)) {
      return;
    }
    if (!mounted) return;
    try {
      final child = widget.control.agent.useRunData(
        run.id,
        request.$1,
        request.$2,
        share: share,
      );
      widget.onSelect(child);
    } catch (error) {
      widget.message(readableError(error));
    }
  }

  Future<void> _reviewCheckpoint(RunRecord run) async {
    final choice = await chooseCheckpointReviewer(context, widget.control, run);
    if (!mounted || choice == null) return;
    try {
      final remote = !choice.reviewer.provider.local;
      if (remote) {
        final host = choice.reviewer.provider.base.host;
        final allowed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Share this checkpoint with the reviewer?'),
            content: Text(
              'Xpozio will send the objective, previous replies, relevant source excerpts, and the saved draft to $host for review.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Share and continue'),
              ),
            ],
          ),
        );
        if (!mounted || allowed != true) return;
      }
      if (_filter != null) setState(() => _filter = null);
      widget.control.agent.resumeWithReviewer(
        run.id,
        choice.reviewer,
        extraActions: choice.extraActions,
        shareWithReviewer: remote,
      );
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    }
  }

  Widget _artifact(
    RunRecord run,
    Artifact artifact, {
    bool provisional = false,
  }) {
    final markdown = artifact.kind == OutputKind.markdown;
    final approved = widget.control.store
        .scopedSources(run.id, includeArchived: true)
        .where((row) => artifact.evidence.contains(row['id']))
        .toList();
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.insert_drive_file_outlined,
                size: 19,
                color: context.palette.mint,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  artifact.title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(width: 8),
              ControlHint(
                message: markdown ? 'Copy Markdown' : 'Copy deliverable',
                child: IconButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: artifact.body));
                    if (mounted) widget.message('Deliverable copied.');
                  },
                  icon: const Icon(Icons.content_copy_outlined, size: 17),
                ),
              ),
              if (!provisional) _exportButton(artifact),
            ],
          ),
          if (provisional || !run.status.hasFinalArtifact)
            Text(
              provisional ? 'Updates as evidence is collected' : 'Draft',
              style: TextStyle(color: context.palette.amber),
            ),
          const SizedBox(height: 12),
          Container(
            constraints: BoxConstraints(
              maxHeight: markdown
                  ? run.status == RunStatus.running
                        ? 242
                        : 385
                  : 340,
            ),
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              color: context.palette.canvas,
              border: Border.all(color: context.palette.border),
              borderRadius: BorderRadius.circular(8),
            ),
            child: SingleChildScrollView(
              key: PageStorageKey('deliverable-preview-${run.id}'),
              primary: false,
              child: markdown
                  ? _formattedMarkdown(
                      reportPreview(artifact.title, artifact.body),
                    )
                  : SelectableText(
                      artifact.body,
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 12,
                        height: 1.6,
                      ),
                    ),
            ),
          ),
          if (markdown)
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () => _openReport(run.id, artifact),
                  icon: const Icon(Icons.open_in_full, size: 15),
                  label: Text(
                    run.status.hasFinalArtifact
                        ? 'Read full report'
                        : 'Read working draft',
                  ),
                ),
                _refineButton(context, run, artifact),
              ],
            ),
          if (widget.control.agent.canDirect(run)) ...[
            const Divider(height: 18),
            _directionBar(run),
          ],
          if (!markdown && approved.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Label('RECORDED SOURCES'),
            const SizedBox(height: 4),
            for (final row in approved)
              Text(
                '${row['title']} · ${row['origin']}',
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              ),
          ],
        ],
      ),
    );
  }

  Widget _refineButton(
    BuildContext context,
    RunRecord run,
    Artifact draft, {
    bool closeReader = false,
  }) => TextButton.icon(
    onPressed: widget.control.draftRefinement(run.id)?.running == true
        ? null
        : () => _requestDraftRefinement(
            context,
            run,
            draft,
            instruction:
                widget.control.draftRefinement(run.id)?.instruction ?? '',
            closeReader: closeReader,
          ),
    icon: const Icon(Icons.auto_fix_high, size: 16),
    label: const Text('Refine into note'),
  );

  Future<void> _requestDraftRefinement(
    BuildContext launchContext,
    RunRecord run,
    Artifact draft, {
    String instruction = '',
    bool closeReader = false,
  }) async {
    final provider = run.model.isEmpty
        ? run.spec.provider
        : run.spec.provider.withModel(run.model);
    final request = await showDialog<String>(
      context: launchContext,
      builder: (_) => DraftRefinementDialog(
        provider: provider,
        draft: draft,
        instruction: instruction,
      ),
    );
    if (!mounted || request == null) return;
    try {
      final started = widget.control.startDraftRefinement(
        run.id,
        draft,
        provider,
        request,
      );
      if (started &&
          closeReader &&
          launchContext.mounted &&
          ModalRoute.of(launchContext)?.isCurrent == true) {
        Navigator.pop(launchContext);
      }
    } catch (error) {
      widget.message(readableError(error));
    }
  }

  Widget _draftRefinementPanel(RunRecord run, DraftRefinement refinement) {
    final error = refinement.error;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            refinement.running
                ? 'Refining draft in the background…'
                : error == null
                ? 'Refined note is ready'
                : 'Draft refinement failed',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (refinement.running) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 3),
          ],
          if (error != null) ...[
            const SizedBox(height: 6),
            Text(error, style: TextStyle(color: context.palette.red)),
          ],
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (refinement.note != null)
                FilledButton.tonalIcon(
                  onPressed: () => _reviewDraftNote(run, refinement),
                  icon: const Icon(Icons.notes, size: 16),
                  label: const Text('Review note'),
                ),
              if (error != null)
                OutlinedButton(
                  onPressed: () => _requestDraftRefinement(
                    context,
                    run,
                    refinement.draft,
                    instruction: refinement.instruction,
                  ),
                  child: const Text('Try again'),
                ),
              TextButton(
                onPressed: () => widget.control.dismissDraftRefinement(run.id),
                child: Text(
                  refinement.running
                      ? 'Cancel refinement'
                      : error == null
                      ? 'Discard note'
                      : 'Dismiss',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _reviewDraftNote(
    RunRecord run,
    DraftRefinement refinement,
  ) async {
    final note = refinement.note;
    if (note == null) return;
    final action = await showDialog<DraftNoteAction>(
      context: context,
      builder: (_) => DraftNoteDialog(
        control: widget.control,
        runId: run.id,
        draft: refinement.draft,
        note: note,
        onLink: _openLink,
        onExport: (artifact, format) => _export(artifact, format: format),
      ),
    );
    if (!mounted) return;
    if (action == DraftNoteAction.saved) {
      widget.control.dismissDraftRefinement(run.id);
      widget.message('Note saved to Memory.');
    } else if (action == DraftNoteAction.changeInstructions) {
      await _requestDraftRefinement(
        context,
        run,
        refinement.draft,
        instruction: refinement.instruction,
      );
    }
  }

  Widget _directionBar(RunRecord run, {bool reader = false}) =>
      _RunDirectionBar(
        key: ValueKey((run.id, reader)),
        pending: widget.control.store.hasPendingDirections(run.id),
        canWrite: run.spec.canWrite && widget.control.store.hasRunData(run),
        onSend: (direction, writeReport) => widget.control.agent.sendDirection(
          run.id,
          direction,
          writeReport: writeReport,
        ),
      );

  Widget _formattedMarkdown(String content) =>
      ReportMarkdown(content: content, onLink: _openLink);

  Widget _liveSession(RunRecord run, List<RunEvent> events) {
    final agent = widget.control.agent;
    final current = agent.activeId == run.id;
    final live = [
      ...events.reversed
          .where((event) => event.kind != 'model' && event.kind != 'verify')
          .take(1),
      if (current) ...agent.liveActivity(run.id),
    ];
    final recent = live.indexed.toList()
      ..sort((first, second) {
        final byTime = second.$2.time.compareTo(first.$2.time);
        return byTime == 0 ? second.$1.compareTo(first.$1) : byTime;
      });
    final colors = context.palette;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.timeline_outlined, size: 20, color: colors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Live session',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (current) StatusTag('Live', colors.accent),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show live activity'),
            value: _showLive,
            onChanged: (value) => setState(() => _showLive = value),
          ),
          if (agent.activity case final activity? when current) ...[
            Text(
              activity,
              style: TextStyle(
                color: colors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (_showLive && current)
            StreamBuilder<String>(
              key: ValueKey('worker-output-${run.id}'),
              stream: agent.workerOutput,
              initialData: agent.liveOutput,
              builder: (context, snapshot) {
                final text = snapshot.data ?? '';
                if (text.isEmpty) return const SizedBox.shrink();
                return Container(
                  constraints: const BoxConstraints(maxHeight: 165),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.canvas,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    reverse: true,
                    child: Semantics(
                      label: 'Live model output',
                      container: true,
                      excludeSemantics: isWindowsUi,
                      child: Text(
                        text,
                        style: TextStyle(
                          color: colors.ink,
                          fontFamily: 'Consolas',
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          if (_showLive)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 230),
              child: ListView.builder(
                key: PageStorageKey('live-session-${run.id}'),
                primary: false,
                shrinkWrap: true,
                padding: const EdgeInsets.only(right: 10),
                itemCount: recent.take(16).length,
                itemBuilder: (context, index) {
                  final entry = recent[index].$2;
                  final detail =
                      current && index == 0 && entry.kind == 'finding'
                      ? entry.detail
                      : _activityDetail(entry);
                  final color = current && index == 0
                      ? colors.accent
                      : colors.ink;
                  return Container(
                    padding: const EdgeInsets.fromLTRB(12, 5, 0, 11),
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(color: colors.border)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          timeLabel(context, entry.time),
                          style: TextStyle(color: colors.faded, fontSize: 11),
                        ),
                        Text(
                          entry.title,
                          style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (detail.isNotEmpty) _formattedMarkdown(detail),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openLink(String? href) async {
    final uri = reportLink(href);
    try {
      if (uri == null ||
          !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw const FormatException('This report link could not be opened.');
      }
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    }
  }

  Future<void> _openReport(String id, Artifact initial) => showDialog<void>(
    context: context,
    builder: (dialog) => ListenableBuilder(
      listenable: widget.control,
      builder: (_, _) {
        final store = widget.control.store;
        final run = store.run(id);
        final saved = store.artifact(id);
        final draft = run?.status.hasFinalArtifact != true;
        final artifact = run != null && draft
            ? workingReport(store, run, base: saved) ?? initial
            : saved ?? initial;
        return ReportReader(
          label: draft ? 'Working draft' : 'Report',
          title: artifact.title,
          content: artifact.body,
          onLink: _openLink,
          actions: [
            if (run != null)
              _refineButton(dialog, run, artifact, closeReader: true),
            if (saved != null) _exportButton(saved),
          ],
          footer: run != null && widget.control.agent.canDirect(run)
              ? _directionBar(run, reader: true)
              : null,
        );
      },
    ),
  );

  Widget _exportButton(Artifact artifact) =>
      artifact.kind == OutputKind.markdown
      ? PopupMenuButton<ReportFormat>(
          tooltip: 'Export report',
          onSelected: (format) => _export(artifact, format: format),
          itemBuilder: (_) => [
            for (final format in ReportFormat.values)
              PopupMenuItem(
                value: format,
                child: Text('${format.label} (.${format.extension})'),
              ),
          ],
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 9, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.download, size: 17),
                SizedBox(width: 6),
                Text('Export'),
                Icon(Icons.arrow_drop_down, size: 17),
              ],
            ),
          ),
        )
      : OutlinedButton.icon(
          onPressed: () => _export(artifact),
          icon: const Icon(Icons.download, size: 17),
          label: const Text('Export'),
        );

  String _activityDetail(RunEvent event) {
    if (event.kind == 'finding') {
      return 'A finding was recorded from a source read during the run.';
    }
    if (event.kind != 'state') return event.detail;
    return switch (event.title) {
      'Run completed' => 'The result is ready to read.',
      'Answer provided' => 'The answer is ready to read.',
      'Report saved with review unavailable' =>
        'The report was saved while review was unavailable.',
      'Review the deliverable' ||
      'Objective needs review' => 'The result is ready for review.',
      'Draft needs review' ||
      'Checkpoint needs attention' ||
      'Action budget reached' =>
        event.detail.split('\n\nDraft answer\n\n').first,
      _ => event.detail,
    };
  }

  Widget _event(RunEvent event, bool last) {
    final detail = _activityDetail(event);
    final (icon, color) = switch (event.kind) {
      'tool' => (Icons.build_outlined, context.palette.accent),
      'browser' => (Icons.language_outlined, context.palette.accent),
      'finding' => (Icons.notes_outlined, context.palette.mint),
      'direction' ||
      'direction_write' => (Icons.chat_bubble_outline, context.palette.accent),
      'direction_picked_up' => (Icons.check, context.palette.mint),
      'model' => (Icons.hub_outlined, context.palette.accent),
      'error' => (Icons.error_outline, context.palette.amber),
      'verify' => (Icons.verified_outlined, context.palette.mint),
      'reviewer' => (Icons.fact_check_outlined, context.palette.mint),
      _ => (Icons.circle_outlined, context.palette.muted),
    };
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .09),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(icon, size: 15, color: color),
              ),
              if (!last)
                Expanded(
                  child: Container(width: 1, color: context.palette.border),
                ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12, top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (detail.isNotEmpty)
                    SelectableText(
                      detail,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.palette.muted,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            timeLabel(context, event.time),
            style: TextStyle(color: context.palette.faded, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Future<void> _export(Artifact artifact, {ReportFormat? format}) async {
    try {
      final slug = artifact.title
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
          .replaceAll(RegExp(r'^-+|-+$'), '');
      final extension = format?.extension ?? artifact.kind.extension;
      final location = await getSaveLocation(
        suggestedName:
            '${slug.isEmpty ? 'xpozio-deliverable' : clip(slug, 75)}.$extension',
        acceptedTypeGroups: [
          XTypeGroup(
            label: format?.label ?? artifact.kind.label,
            extensions: [extension],
          ),
        ],
      );
      if (location == null) return;
      final bytes = format == null
          ? Uint8List.fromList(utf8.encode(artifact.body))
          : await exportReport(format, artifact.title, artifact.body);
      await XFile.fromData(bytes).saveTo(location.path);
      if (mounted) {
        widget.message(
          format == null
              ? 'Deliverable exported.'
              : 'Report exported as ${format.label}.',
        );
      }
    } catch (error) {
      if (mounted) widget.message(readableError(error));
    }
  }

  Future<void> _delete(RunRecord run) async {
    if (!await confirmDelete(
      context,
      'Delete run?',
      'Delete its checkpoint, timeline, and saved deliverable from Xpozio.',
    )) {
      return;
    }
    if (!mounted) return;
    widget.control.store.deleteRun(run.id);
    widget.control.dismissDraftRefinement(run.id);
    widget.control.update();
  }
}

class _RunDirectionBar extends StatefulWidget {
  const _RunDirectionBar({
    required super.key,
    required this.pending,
    required this.canWrite,
    required this.onSend,
  });

  final bool pending;
  final bool canWrite;
  final void Function(String, bool) onSend;

  @override
  State<_RunDirectionBar> createState() => _RunDirectionBarState();
}

class _RunDirectionBarState extends State<_RunDirectionBar> {
  final _input = TextEditingController();
  String? _error;

  void _submit({bool writeReport = false}) {
    try {
      widget.onSend(_input.text, writeReport);
      _input.clear();
      setState(() => _error = null);
    } catch (error) {
      setState(() => _error = readableError(error));
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: _input,
        minLines: 1,
        maxLines: 3,
        maxLength: 1800,
        decoration: InputDecoration(
          labelText: 'Tell the agent what to do next',
          hintText: 'Focus on the results with direct links',
          errorText: _error,
          counterText: '',
        ),
        onChanged: (_) => setState(() => _error = null),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          FilledButton.tonalIcon(
            onPressed: _input.text.trim().isEmpty ? null : () => _submit(),
            icon: const Icon(Icons.send_outlined, size: 16),
            label: const Text('Send direction'),
          ),
          if (widget.canWrite)
            OutlinedButton.icon(
              onPressed: () => _submit(writeReport: true),
              icon: const Icon(Icons.description_outlined, size: 16),
              label: const Text('Write report now'),
            ),
        ],
      ),
      if (widget.pending) ...[
        const SizedBox(height: 6),
        Semantics(
          liveRegion: true,
          child: Text(
            'Direction queued for the next step.',
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
        ),
      ],
    ],
  );
}

class _UseRunDataDialog extends StatefulWidget {
  const _UseRunDataDialog({required this.canWrite});

  final bool canWrite;

  @override
  State<_UseRunDataDialog> createState() => _UseRunDataDialogState();
}

class _UseRunDataDialogState extends State<_UseRunDataDialog> {
  final _task = TextEditingController();
  OutputKind _output = OutputKind.answer;

  void _fill(String task, OutputKind kind) => setState(() {
    _task.text = task;
    _output = kind;
  });

  @override
  void dispose() {
    _task.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Use gathered data'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Start a follow-up using the sources available now.'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ActionChip(
                  label: const Text('Summarize'),
                  onPressed: () => _fill(
                    'Summarize the key findings and call out any gaps.',
                    OutputKind.answer,
                  ),
                ),
                if (widget.canWrite) ...[
                  ActionChip(
                    label: const Text('Write a report'),
                    onPressed: () => _fill(
                      'Write a report from these findings. Include the relevant links and highlight any gaps.',
                      OutputKind.markdown,
                    ),
                  ),
                  ActionChip(
                    label: const Text('Make a table'),
                    onPressed: () => _fill(
                      'Organize the gathered results in a table with links and the main details.',
                      OutputKind.csv,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _task,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'What should the agent do next?',
              ),
              minLines: 2,
              maxLines: 5,
              maxLength: 3000,
              onChanged: (_) => setState(() {}),
            ),
            if (widget.canWrite)
              DropdownButton<OutputKind>(
                value: _output,
                isExpanded: true,
                onChanged: (kind) {
                  if (kind != null) setState(() => _output = kind);
                },
                items: [
                  for (final kind in OutputKind.values)
                    DropdownMenuItem(value: kind, child: Text(kind.label)),
                ],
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
        onPressed: _task.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, (_task.text.trim(), _output)),
        child: const Text('Queue follow-up'),
      ),
    ],
  );
}

class _ExecutionTimeline extends StatefulWidget {
  const _ExecutionTimeline({
    required super.key,
    required this.events,
    required this.item,
    required this.activity,
  });

  final List<RunEvent> events;
  final Widget Function(RunEvent, bool) item;
  final String? activity;

  @override
  State<_ExecutionTimeline> createState() => _ExecutionTimelineState();
}

class _ExecutionTimelineState extends State<_ExecutionTimeline> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final scrolled = _scroll.offset > 8;
      if (scrolled != _scrolled) setState(() => _scrolled = scrolled);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final events = widget.events;
    final height = (MediaQuery.sizeOf(context).height * .60).clamp(
      180.0,
      680.0,
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 36,
            child: Row(
              children: [
                Icon(
                  Icons.route_outlined,
                  size: 20,
                  color: context.palette.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Execution timeline',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (_scrolled)
                  HintIconButton(
                    tooltip: 'Jump to latest activity',
                    onPressed: () => _scroll.animateTo(
                      0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOut,
                    ),
                    icon: const Icon(Icons.vertical_align_top, size: 18),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            widget.activity ?? 'Newest first · ${events.length} events',
            style: TextStyle(
              color: widget.activity == null
                  ? context.palette.muted
                  : context.palette.accent,
              fontSize: 12,
            ),
          ),
          const Divider(height: 22),
          if (events.isEmpty)
            const Text('Activity will appear when the run starts.')
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: height),
              child: Scrollbar(
                controller: _scroll,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(
                    context,
                  ).copyWith(scrollbars: false),
                  child: ListView.builder(
                    controller: _scroll,
                    primary: false,
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(right: 10),
                    itemCount: events.length,
                    itemBuilder: (context, index) => widget.item(
                      events[events.length - 1 - index],
                      index == events.length - 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
