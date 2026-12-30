import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/sources.dart';
import '../core/memory.dart';
import '../core/store.dart';
import '../core/task_route.dart';
import '../core/transport.dart';
import '../core/types.dart';
import '../core/workspace_apps.dart';
import 'pages/appearance_page.dart';
import 'pages/calculator_page.dart';
import 'controller.dart';
import 'design.dart';
import 'pages/desktop_guide_page.dart';
import 'pages/form_page.dart';
import 'pages/library_pages.dart';
import 'pages/memory_page.dart';
import 'pages/paint_page.dart';
import 'pages/runs_page.dart';
import 'pages/reviewer_settings.dart';
import 'pages/sandbox_page.dart';
import 'pages/system_pages.dart';
import 'pages/tools_page.dart';
import 'pages/web_settings_page.dart';

enum Area {
  overview('Overview', Icons.space_dashboard_outlined),
  runs('Runs', Icons.route_outlined),
  sources('Sources', Icons.snippet_folder_outlined),
  memory('Memory', Icons.psychology_outlined),
  workflows('Workflows', Icons.account_tree_outlined),
  webForms('Web forms', Icons.web_asset_outlined),
  models('Models', Icons.hub_outlined),
  reviewerSettings('Reviewer settings', Icons.fact_check_outlined),
  webSettings('Web settings', Icons.settings_outlined),
  desktop('Desktop view', Icons.desktop_windows_outlined),
  desktopGuide('Desktop guide', Icons.ads_click_outlined),
  sandbox('Code sandbox', Icons.code_outlined),
  tools('Tools', Icons.build_circle_outlined),
  calculator('Calculator', Icons.calculate_outlined),
  paint('Paint', Icons.palette_outlined),
  toolCatalog('Model tools', Icons.extension_outlined),
  settings('Settings', Icons.settings_outlined),
  appearance('Appearance', Icons.palette_outlined),
  permissions('Permissions', Icons.shield_outlined);

  const Area(this.label, this.icon);
  final String label;
  final IconData icon;

  Area get group => switch (this) {
    memory ||
    webForms ||
    desktop ||
    desktopGuide ||
    sandbox ||
    calculator ||
    paint ||
    toolCatalog => tools,
    models ||
    reviewerSettings ||
    webSettings ||
    appearance ||
    permissions => settings,
    _ => this,
  };
}

class Console extends StatefulWidget {
  const Console({
    super.key,
    required this.store,
    required this.appearance,
    required this.onAppearance,
  });
  final Store store;
  final WorkspaceAppearance appearance;
  final ValueChanged<WorkspaceAppearance> onAppearance;

  @override
  State<Console> createState() => _ConsoleState();
}

enum _ModelOption { settings, automatic, refresh }

class _ConsoleState extends State<Console> {
  late final Controller control;
  final objective = TextEditingController();
  final focus = FocusNode();
  final Set<String> sourceIds = {};
  Area area = Area.overview;
  String _formObjective = '';
  String _formAddress = '';
  (String, String)? _application;
  final _openedApplications = <String>{};
  String _desktopObjective = '';
  String _sandboxObjective = '';
  (String, int)? _paintRunImage;
  int _paintRequest = 0;
  bool _automaticForms = false;
  OutputKind output = OutputKind.answer;
  bool outputSelected = false;
  (ProviderKind, String, String)? _runModel;
  bool canWrite = true;
  int budget = 12;
  RunPriority priority = RunPriority.normal;
  String? selectedRun;
  bool starting = false;
  ResearchRequest? research;
  bool skipResearch = false;
  bool useCalculator = false;
  bool useNotepad = false;
  bool usePaint = false;
  bool useExplorer = false;
  bool recallMemory = false;
  bool useTeam = false;
  final Set<String> prerequisites = {};
  bool includePrerequisiteOutputs = false;
  WorkspacePalette? _windowPalette;

  String? get _modelOverride => switch (_runModel) {
    (final kind, final endpoint, final model)
        when kind == control.provider.kind &&
            endpoint == control.provider.endpoint =>
      model,
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    control = Controller(widget.store);
    control.addListener(_notice);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = context.palette;
    if (colors == _windowPalette) return;
    _windowPalette = colors;
    control.updateWindowAppearance(
      dark: colors.brightness == Brightness.dark,
      background: colors.rail.toARGB32(),
      foreground: colors.ink.toARGB32(),
    );
  }

  void _notice() {
    if (_modelOverride == null) _runModel = null;
    final notice = control.notice;
    if (notice != null) {
      control.notice = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final runId = notice.runId;
        _message(
          notice.message,
          action: runId == null
              ? null
              : SnackBarAction(
                  label: 'View run',
                  onPressed: () {
                    if (control.store.run(runId) != null) viewRun(runId);
                  },
                ),
        );
      });
    }
    final runId = selectedRun;
    if (area != Area.runs || runId == null) return;
    final question = control.store.pendingQuestion(runId);
    if (question == null ||
        question.kind != RunQuestionKind.jobBrowser ||
        _openedApplications.contains(question.id)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          area != Area.runs ||
          selectedRun != runId ||
          _openedApplications.contains(question.id)) {
        return;
      }
      final run = control.store.run(runId);
      if (run?.status == RunStatus.waitingInput &&
          control.store.pendingQuestion(runId)?.id == question.id) {
        _openApplication(run!, question);
      }
    });
  }

  void _message(String text, {SnackBarAction? action}) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(text), width: 460, action: action));

  void navigate(Area next) => setState(() {
    if (next == Area.desktopGuide) _desktopObjective = '';
    if (next == Area.sandbox) _sandboxObjective = '';
    if (area == Area.webForms && next != Area.webForms) {
      _formObjective = '';
      _formAddress = '';
      _automaticForms = false;
      _application = null;
    }
    area = next;
  });

  void viewRun(String id) => setState(() {
    _application = null;
    selectedRun = id;
    area = Area.runs;
  });

  void _openApplication(RunRecord run, RunQuestion question) {
    try {
      final pending = control.store.requireQuestion(run.id, question.id);
      if (pending.kind == RunQuestionKind.jobForm) {
        control.agent.recheckJobLink(run.id, question.id);
        return;
      }
      if (pending.kind != RunQuestionKind.jobBrowser) return;
      final address = publicAddress(pending.target ?? '').toString();
      setState(() {
        _openedApplications.add(question.id);
        _formAddress = address;
        _formObjective = run.spec.objective.replaceAll(
          RegExp(r'https?://[^\s<>"]+', caseSensitive: false),
          'the selected application site',
        );
        _application = (run.id, question.id);
        _automaticForms = true;
        area = Area.webForms;
      });
    } catch (error) {
      _message(readableError(error));
    }
  }

  void _confirmApplication() {
    final task = _application;
    if (task == null) return;
    try {
      control.agent.confirmJobForm(task.$1, task.$2);
      viewRun(task.$1);
    } catch (error) {
      _message(readableError(error));
    }
  }

  Future<void> _selectSources() async {
    if (control.sources.isEmpty) {
      navigate(Area.sources);
      return;
    }
    final result = await chooseSources(context, control.sources, sourceIds);
    if (result != null && mounted) {
      setState(
        () => sourceIds
          ..clear()
          ..addAll(result),
      );
    }
  }

  Future<void> _webResearch() async {
    final suggested = sourceOnlyObjective(objective.text)
        ? null
        : suggestResearch(objective.text, defaultToWeb: true);
    final result = await chooseWebResearch(
      context,
      suggested:
          research ??
          (suggested == null
              ? null
              : ResearchRequest(
                  suggested.kind,
                  suggested.input,
                  followPages: true,
                )),
    );
    if (!mounted || result == null) return;
    setState(() {
      research = result.$1;
      skipResearch = !result.$2;
    });
  }

  Future<bool> _approveNotepad() async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Use Microsoft Notepad?'),
          content: const SizedBox(
            width: 410,
            child: Text(
              'This run can open and edit one new Notepad draft and save a plain-text copy inside this Xpozio workspace.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Allow for this run'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _toggleNotepad() async {
    final enabled = !useNotepad && await _approveNotepad();
    if (mounted) setState(() => useNotepad = enabled);
  }

  Future<bool> _approveExplorer() async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Use File Explorer?'),
            content: const SizedBox(
              width: 420,
              child: Text(
                'Open the workspace output folder or select this run’s image in File Explorer.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Allow for this run'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _toggleExplorer() async {
    final enabled = !useExplorer && await _approveExplorer();
    if (mounted) setState(() => useExplorer = enabled);
  }

  Future<void> _choosePrerequisites() async {
    final candidates = control.runs
        .where(
          (run) => !{
            RunStatus.failed,
            RunStatus.review,
            RunStatus.cancelled,
          }.contains(run.status),
        )
        .toList();
    if (candidates.isEmpty) {
      _message('Start a run before selecting it as a prerequisite.');
      return;
    }
    final selected = prerequisites.intersection(
      candidates.map((run) => run.id).toSet(),
    );
    var carryOutputs = includePrerequisiteOutputs;
    final result = await showDialog<(Set<String>, bool)>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Run after other objectives'),
          content: SizedBox(
            width: 500,
            height: 300,
            child: ListView(
              children: [
                const Text(
                  'This objective starts after every selected run completes.',
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Use prerequisite results as sources'),
                  subtitle: const Text(
                    'The next run can read each completed report or answer.',
                  ),
                  value: carryOutputs,
                  onChanged: (value) => update(() => carryOutputs = value),
                ),
                for (final run in candidates)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      run.spec.objective,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(run.status.label),
                    value: selected.contains(run.id),
                    onChanged: selected.contains(run.id) || selected.length < 8
                        ? (checked) => update(() {
                            if (checked == true) {
                              selected.add(run.id);
                            } else {
                              selected.remove(run.id);
                            }
                          })
                        : null,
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
              onPressed: () => Navigator.pop(dialog, (selected, carryOutputs)),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (mounted && result != null) {
      setState(() {
        prerequisites
          ..clear()
          ..addAll(result.$1);
        includePrerequisiteOutputs = result.$1.isNotEmpty && result.$2;
      });
    }
  }

  void _reuse(RunSpec spec) {
    final available = control.sources.map((source) => source.id).toSet();
    setState(() {
      objective.text = spec.objective;
      output = canWrite ? spec.output : OutputKind.answer;
      outputSelected = !spec.inferOutput;
      priority = spec.priority;
      useTeam = spec.team;
      recallMemory = false;
      sourceIds
        ..clear()
        ..addAll(spec.sourceIds.where(available.contains));
      research = null;
      skipResearch = spec.webDisabled;
      useCalculator = false;
      useNotepad = false;
      usePaint = false;
      useExplorer = false;
      prerequisites.clear();
      includePrerequisiteOutputs = false;
      area = Area.overview;
    });
  }

  Future<void> _chooseInstalledApp() async {
    try {
      final apps = await WorkspaceApps.installed(StopSignal());
      if (!mounted) return;
      final app = await chooseInstalledApp(context, apps);
      if (!mounted || app == null) return;
      objective.text = 'Open ${app.label}';
      await _submit(selectedApp: app);
    } catch (error) {
      if (mounted) _message(readableError(error));
    }
  }

  Future<void> _submit({InstalledApp? selectedApp}) async {
    if (starting) return;
    if (objective.text.trim().isEmpty) {
      focus.requestFocus();
      _message('Enter an objective to start a run.');
      return;
    }
    setState(() => starting = true);
    try {
      final goal = objective.text;
      final configured = control.provider;
      final selectedProvider = switch (_modelOverride) {
        final model? => configured.withModel(model),
        null => configured,
      };
      final existing = control.sources.map((source) => source.id).toSet();
      final selected = sourceIds.intersection(existing).toList();
      if (Platform.isWindows &&
          selectedApp == null &&
          jobApplicationObjective(goal)) {
        const provider = ProviderConfig();
        final reviewer = control.store.reviewerConfig;
        final share = reviewer?.provider.local == false;
        if (share &&
            !await consentToProvider(context, provider, reviewer: reviewer)) {
          return;
        }
        if (!mounted) return;
        final id = control.agent.submit(
          RunSpec(
            objective: goal,
            sourceIds: const [],
            output: OutputKind.answer,
            provider: provider,
            reviewer: reviewer,
            share: share,
            canWrite: false,
            maxSteps: budget,
            priority: priority,
            prerequisites: prerequisites.toList(),
          ),
        );
        prerequisites.clear();
        includePrerequisiteOutputs = false;
        viewRun(id);
        return;
      }
      final route = inferTaskRoute(
        goal,
        windows: Platform.isWindows,
        hasSources: selected.isNotEmpty,
        defaultToWeb: true,
      );
      if (route.openUtility case final utility? when selectedApp == null) {
        navigate(switch (utility) {
          BuiltInUtility.calculator => Area.calculator,
          BuiltInUtility.paint => Area.paint,
        });
        return;
      }
      if (route.webForm && selectedApp == null) {
        final address = route.website;
        setState(() {
          _formObjective = goal.replaceAllMapped(
            RegExp(r'https://[^\s<>"]+', caseSensitive: false),
            (match) {
              final link = Uri.tryParse(match[0]!);
              return link != null && link.hasAuthority
                  ? link
                        .replace(userInfo: '', query: '', fragment: '')
                        .toString()
                        .replaceFirst(RegExp(r'[?#]+$'), '')
                  : 'the site';
            },
          );
          _formAddress = address ?? '';
          _automaticForms = true;
          area = Area.webForms;
        });
        return;
      }
      if (Platform.isWindows &&
          selectedApp == null &&
          desktopGuideRequest(goal)) {
        setState(() {
          _desktopObjective = goal;
          area = Area.desktopGuide;
        });
        return;
      }
      if (Platform.isWindows &&
          selectedApp == null &&
          RegExp(
            r'\b(?:code|python) sandbox\b|\b(?:in|inside|using) (?:the |a )?sandbox\b',
            caseSensitive: false,
          ).hasMatch(goal)) {
        setState(() {
          _sandboxObjective = goal;
          area = Area.sandbox;
        });
        return;
      }
      final launch = route.launchApp;
      var installed = selectedApp;
      final requested = installedAppRequest(goal);
      if (Platform.isWindows &&
          launch == null &&
          installed == null &&
          requested != null &&
          research == null &&
          !route.notepad &&
          !route.paint &&
          !route.explorer &&
          !route.calculator) {
        final apps = await WorkspaceApps.installed(StopSignal());
        if (!mounted) return;
        final matches = matchInstalledApps(apps, requested);
        if (matches.length > 1) {
          installed = await chooseInstalledApp(context, matches);
          if (!mounted || installed == null) return;
        } else {
          installed = matches.firstOrNull;
        }
        if (installed == null && route.research == null) {
          _message(
            'No installed app matches “$requested”. Use Installed apps to see the Windows catalog.',
          );
          return;
        }
      }
      final launchOnly = launch != null || installed != null;
      final notepad = !launchOnly && (useNotepad || route.notepad);
      final paint = !launchOnly && (usePaint || route.paint);
      final explorer = !launchOnly && (useExplorer || route.explorer);
      final calculator = !launchOnly && (useCalculator || route.calculator);
      if (notepad && !canWrite) {
        _message(
          'Enable deliverable writing in Permissions to create a Notepad draft.',
        );
        return;
      }
      if (paint && !canWrite) {
        _message(
          'Enable deliverable writing in Permissions to create a Paint image.',
        );
        return;
      }
      final webDisabled = skipResearch || sourceOnlyObjective(goal);
      final automaticLookup =
          !launchOnly &&
              research == null &&
              !webDisabled &&
              (!(calculator || notepad || paint || explorer) ||
                  suggestResearch(goal) != null)
          ? route.research
          : null;
      var lookup = launchOnly || webDisabled
          ? null
          : research ?? automaticLookup;
      final visibleResearch =
          Platform.isWindows &&
          lookup != null &&
          (research != null ||
              lookup.kind == ResearchKind.browser ||
              suggestResearch(goal) != null);
      if (automaticLookup != null &&
          (automaticLookup.kind == ResearchKind.web ||
              automaticLookup.kind == ResearchKind.news)) {
        lookup = ResearchRequest(
          automaticLookup.kind,
          automaticLookup.input,
          followPages: true,
        );
      }
      if (lookup != null) lookup = validateResearch(lookup);
      final carryOutputs = !launchOnly && includePrerequisiteOutputs;
      final reserved =
          (lookup == null ? 0 : 1) + (carryOutputs ? prerequisites.length : 0);
      if (selected.length + reserved > 12) {
        _message('Remove a selected source to make room for new observations.');
        return;
      }
      final provider = launchOnly ? const ProviderConfig() : selectedProvider;
      final room = 12 - reserved - selected.length;
      if (!launchOnly && recallMemory && provider.local && room > 0) {
        final signal = StopSignal();
        control.setInteractiveActivity('Searching local memory', signal);
        try {
          final library = MemoryLibrary(control.store, provider);
          final relevant = await library.recall(
            goal,
            signal,
            limit: math.min(room, 3),
          );
          signal.check();
          if (!mounted) return;
          for (final note in relevant.notes) {
            final id = library.addToSources(note);
            if (!selected.contains(id)) selected.add(id);
          }
        } on Interrupted {
          if (mounted) _message('Memory search stopped.');
          return;
        } finally {
          control.setInteractiveActivity(null);
        }
      }
      final reviewer = control.store.reviewerConfig;
      final share = !provider.local || reviewer?.provider.local == false;
      if (share &&
          !await consentToProvider(context, provider, reviewer: reviewer)) {
        return;
      }
      if (!mounted) return;
      final id = control.agent.submit(
        RunSpec(
          objective: goal,
          sourceIds: selected,
          output: launchOnly || !canWrite
              ? OutputKind.answer
              : outputSelected
              ? output
              : requestedOutput(goal) ?? output,
          provider: provider,
          share: share,
          reviewer: reviewer,
          canWrite: canWrite,
          maxSteps: budget,
          research: lookup,
          defaultResearch: automaticLookup != null,
          calculator: calculator,
          notepad: notepad,
          paint: paint,
          explorer: explorer,
          launchApp: installed == null ? launch : null,
          installedApp: installed,
          priority: priority,
          team: !launchOnly && provider.local && useTeam,
          visibleResearch: visibleResearch,
          webDisabled: webDisabled,
          inferOutput: !outputSelected,
          prerequisites: prerequisites.toList(),
          includePrerequisiteOutputs: carryOutputs,
        ),
      );
      research = null;
      skipResearch = false;
      useCalculator = false;
      useNotepad = false;
      usePaint = false;
      useExplorer = false;
      priority = RunPriority.normal;
      useTeam = false;
      recallMemory = false;
      prerequisites.clear();
      includePrerequisiteOutputs = false;
      viewRun(id);
    } catch (error) {
      if (mounted) _message(readableError(error));
    } finally {
      if (mounted) setState(() => starting = false);
    }
  }

  @override
  void dispose() {
    objective.dispose();
    focus.dispose();
    control.removeListener(_notice);
    control.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: AnimatedBuilder(
      animation: control,
      builder: (context, _) => LayoutBuilder(
        builder: (context, viewport) {
          final compact = viewport.maxWidth < 850;
          final running = control.runs
              .where(
                (run) =>
                    run.status == RunStatus.running ||
                    run.status == RunStatus.queued,
              )
              .length;
          return Row(
            children: [
              _Sidebar(
                current: area,
                onSelect: navigate,
                compact: compact,
                running: running,
              ),
              Expanded(
                child: Column(
                  children: [
                    _topBar(running, compact),
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (area != Area.calculator && area != Area.paint)
                            _viewport(area, compact),
                          for (final utility in [Area.calculator, Area.paint])
                            Visibility(
                              key: ValueKey(utility),
                              visible: area == utility,
                              maintainState: true,
                              child: _viewport(utility, compact),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _viewport(Area entry, bool compact) => SingleChildScrollView(
    key: PageStorageKey(entry),
    padding: EdgeInsets.fromLTRB(compact ? 18 : 28, 22, compact ? 18 : 28, 24),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1440),
        child: SizedBox(width: double.infinity, child: _page(entry)),
      ),
    ),
  );

  Widget _topBar(int running, bool compact) => Container(
    decoration: BoxDecoration(
      color: context.palette.canvas,
      border: Border(bottom: BorderSide(color: context.palette.border)),
    ),
    height: 58,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Row(
      children: [
        Expanded(
          child: Row(
            children: [
              if (!compact && area.group == area) ...[
                const Icon(Icons.grid_view_rounded, size: 15),
                const SizedBox(width: 8),
                Text(
                  'Workspace',
                  style: TextStyle(color: context.palette.muted, fontSize: 12),
                ),
                const SizedBox(width: 8),
              ],
              if (area.group != area)
                TextButton(
                  onPressed: () => navigate(area.group),
                  child: Text(area.group.label),
                ),
              if (!compact || area.group != area) ...[
                Icon(
                  Icons.chevron_right,
                  color: context.palette.faded,
                  size: 15,
                ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  area.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (control.runs
                .where((run) => run.status == RunStatus.waitingInput)
                .firstOrNull
            case final awaiting?)
          TextButton.icon(
            onPressed: () => viewRun(awaiting.id),
            icon: const Icon(Icons.chat_bubble_outline, size: 16),
            label: const Text('Waiting for you'),
          ),
        if (Platform.isWindows)
          HintIconButton(
            onPressed: control.toggleActivityOverlay,
            tooltip: control.activityOverlayEnabled
                ? 'Hide activity overlay'
                : 'Show activity overlay',
            icon: Icon(
              control.activityOverlayEnabled
                  ? Icons.picture_in_picture_alt_outlined
                  : Icons.picture_in_picture_outlined,
              size: 17,
            ),
          ),
        if (control.agent.schedulesPaused)
          TextButton(
            onPressed: control.agent.resumeSchedules,
            child: const Text('Resume schedules'),
          ),
        if (running > 0 ||
            control.refiningDrafts ||
            area == Area.desktopGuide ||
            area == Area.sandbox ||
            starting ||
            (!control.agent.schedulesPaused &&
                control.workflows.any((workflow) => workflow.due != null)))
          HintIconButton(
            onPressed: () {
              control.stopInteractive();
              control.agent.emergencyStop();
            },
            tooltip: 'Emergency stop',
            icon: Icon(
              Icons.stop_circle_outlined,
              color: context.palette.amber,
              size: 18,
            ),
          ),
        if (running > 0) ...[
          StatusTag('$running active', context.palette.accent),
          const SizedBox(width: 10),
        ],
        StatusTag(
          control.provider.local ? 'Local runtime' : 'Remote provider',
          control.provider.local ? context.palette.mint : context.palette.amber,
        ),
      ],
    ),
  );

  Widget _page(Area entry) => switch (entry) {
    Area.overview => _overview(),
    Area.runs => RunsPage(
      control: control,
      selected: selectedRun,
      onSelect: viewRun,
      onReuse: _reuse,
      onOpenApplication: _openApplication,
      onOpenPaint: (id) => setState(() {
        _paintRunImage = (id, ++_paintRequest);
        area = Area.paint;
      }),
      onNew: () {
        navigate(Area.overview);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) focus.requestFocus();
        });
      },
      message: _message,
    ),
    Area.sources => SourcesPage(control: control, message: _message),
    Area.memory => MemoryPage(control: control, message: _message),
    Area.workflows => WorkflowsPage(
      control: control,
      message: _message,
      viewRun: viewRun,
    ),
    Area.webForms => FormsPage(
      key: ValueKey(_application),
      control: control,
      initialAddress: _formAddress,
      initialInstructions: _formObjective,
      automatic: _automaticForms,
      onApplicationStatus: _application == null
          ? null
          : (title, detail) {
              if (_application case (
                final id,
                final questionId,
              ) when control.store.pendingQuestion(id)?.id == questionId) {
                control.store.event(id, 'tool', title, detail);
                control.update();
              }
            },
      onApplicationConfirmed: _application == null ? null : _confirmApplication,
      onReturnToRun: _application == null
          ? null
          : () {
              if (_application case (final id, _)) viewRun(id);
            },
    ),
    Area.models => ModelsPage(control: control, message: _message),
    Area.reviewerSettings => ReviewerSettingsPage(
      control: control,
      message: _message,
      selectedRunId: selectedRun,
    ),
    Area.webSettings => WebSettingsPage(control: control, message: _message),
    Area.desktop => DesktopPage(control: control, message: _message),
    Area.desktopGuide => DesktopGuidePage(
      control: control,
      objective: _desktopObjective,
    ),
    Area.sandbox => SandboxPage(
      control: control,
      message: _message,
      objective: _sandboxObjective,
    ),
    Area.tools => _AreaDirectory(
      area: Area.tools,
      sections: const {
        'Built-in utilities': {
          Area.calculator: 'Calculate with decimal numbers.',
          Area.paint: 'Draw, edit images, and export PNGs.',
        },
        'Workspace tools': {
          Area.memory: 'Browse and search saved notes.',
          Area.webForms: 'Work with web forms.',
          Area.desktop: 'Inspect the desktop.',
          Area.desktopGuide: 'Work through actions in Windows apps.',
          Area.sandbox: 'Review and run Python code.',
          Area.toolCatalog: 'Inspect tools available to the model.',
        },
      },
      onSelect: navigate,
    ),
    Area.calculator => const CalculatorPage(),
    Area.paint => PaintPage(
      runImage: _paintRunImage,
      loadRunImage: (id) =>
          WorkspaceApps(control.store.directory, id).readPaintImage(),
    ),
    Area.toolCatalog => ToolsPage(control: control),
    Area.settings => _AreaDirectory(
      area: Area.settings,
      sections: const {
        'Models and web': {
          Area.models: 'Choose a provider, models, and context windows.',
          Area.reviewerSettings: 'Configure independent review.',
          Area.webSettings: 'Manage browser and search settings.',
        },
        'Workspace': {
          Area.appearance: 'Change the workspace theme.',
          Area.permissions: 'Manage run limits and deliverable writing.',
        },
      },
      onSelect: navigate,
    ),
    Area.appearance => AppearancePage(
      selected: widget.appearance,
      onSelect: widget.onAppearance,
    ),
    Area.permissions => PermissionsPage(
      control: control,
      canWrite: canWrite,
      budget: budget,
      onWrite: (value) => setState(() {
        canWrite = value;
        if (!value) output = OutputKind.answer;
      }),
      onBudget: (value) => setState(() => budget = value),
    ),
  };

  Widget _overview() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PageTitle(
        'Overview',
        'Start a task or pick up where you left off.',
      ),
      const SizedBox(height: 20),
      LayoutBuilder(
        builder: (context, bounds) {
          final composer = _composer();
          final recent = _recentRuns();
          final status = _runStatus();
          final runtime = _runtime();
          if (bounds.maxWidth < 865) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                composer,
                const SizedBox(height: 14),
                status,
                const SizedBox(height: 14),
                recent,
                const SizedBox(height: 14),
                runtime,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 8,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [composer, const SizedBox(height: 16), recent],
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                flex: 5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [status, const SizedBox(height: 16), runtime],
                ),
              ),
            ],
          );
        },
      ),
    ],
  );

  Widget _runStatus() {
    final runs = control.runs;
    final active = runs
        .where((run) => run.status == RunStatus.running)
        .toList();
    final queued = runs.where((run) => run.status == RunStatus.queued).toList();
    final waiting = runs
        .where((run) => run.status == RunStatus.waitingInput)
        .toList();
    final spotlight =
        waiting.firstOrNull ?? active.firstOrNull ?? queued.firstOrNull;
    final overview = [
      ('Running', active.length, context.palette.accent),
      ('Queued', queued.length, context.palette.muted),
      ('Needs input', waiting.length, context.palette.amber),
    ];
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Run status', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          Wrap(
            spacing: 18,
            runSpacing: 12,
            children: [
              for (final (label, count, color) in overview)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$count',
                      style: TextStyle(
                        color: count == 0 ? context.palette.muted : color,
                        fontSize: 23,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(label, style: TextStyle(color: context.palette.muted)),
                  ],
                ),
            ],
          ),
          const Divider(height: 24),
          if (spotlight == null)
            Text(
              'No runs in progress.',
              style: TextStyle(color: context.palette.muted),
            )
          else
            _runRow(
              spotlight,
              subtitle: switch (spotlight.status) {
                RunStatus.waitingInput => 'Open this run to respond',
                RunStatus.running =>
                  control.agent.activity ?? 'Run in progress',
                _ => 'Waiting in the queue',
              },
              highlighted: true,
            ),
        ],
      ),
    );
  }

  Widget _recentRuns() => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Recent runs',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            TextButton.icon(
              onPressed: () => navigate(Area.runs),
              icon: const Icon(Icons.arrow_outward, size: 15),
              label: const Text('View all'),
            ),
          ],
        ),
        if (control.runs.isEmpty)
          const EmptyView(
            icon: Icons.route_outlined,
            title: 'No runs yet',
            detail: 'Runs and their deliverables will appear here.',
          )
        else
          for (final (index, run) in control.runs.take(5).indexed) ...[
            if (index > 0) const Divider(height: 1),
            _runRow(run, subtitle: dateLabel(context, run.created)),
          ],
      ],
    ),
  );

  Widget _runRow(
    RunRecord run, {
    required String subtitle,
    bool highlighted = false,
  }) => Material(
    color: highlighted ? context.palette.raised : Colors.transparent,
    borderRadius: BorderRadius.circular(8),
    child: ListTile(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: EdgeInsets.symmetric(horizontal: highlighted ? 11 : 4),
      onTap: () => viewRun(run.id),
      title: Text(
        run.spec.objective,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: highlighted
          ? Icon(Icons.arrow_forward, size: 17, color: context.palette.accent)
          : StatusTag(run.status.label, statusColor(context, run.status)),
    ),
  );

  Widget _composer() {
    final selected = control.sources
        .where((source) => sourceIds.contains(source.id))
        .length;
    final extras = [
      if (useCalculator) 'Calculator',
      if (useNotepad) 'Notepad',
      if (usePaint) 'Paint',
      if (useExplorer) 'File Explorer',
      if (recallMemory) 'Memory',
      if (useTeam) 'Agent team',
      if (priority != RunPriority.normal) '${priority.label} priority',
      if (prerequisites.isNotEmpty) '${prerequisites.length} prerequisites',
    ];
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('New objective', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 5),
          Text(
            'Describe the task and the result you want.',
            style: TextStyle(color: context.palette.muted),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: objective,
            focusNode: focus,
            minLines: 4,
            maxLines: 8,
            maxLength: 3000,
            decoration: const InputDecoration(
              hintText:
                  'Find five backend engineering roles and save a report with links.',
              counterText: '',
            ),
          ),
          const SizedBox(height: 13),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _selectSources,
                icon: const Icon(Icons.attach_file, size: 15),
                label: Text(
                  selected == 0 ? 'Add sources' : '$selected sources',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _webResearch,
                icon: const Icon(Icons.language, size: 15),
                label: Text(
                  skipResearch
                      ? 'Web off'
                      : research?.kind.label ?? 'Web by default',
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ExpansionTile(
            key: const PageStorageKey('overview-run-options'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 13),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            title: const Text('Run options'),
            subtitle: extras.isEmpty
                ? null
                : Text(
                    extras.join(' · '),
                    style: TextStyle(color: context.palette.muted),
                  ),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (Platform.isWindows)
                    OutlinedButton.icon(
                      onPressed: starting ? null : _chooseInstalledApp,
                      icon: const Icon(Icons.apps, size: 15),
                      label: const Text('Installed apps'),
                    ),
                  if (control.provider.local)
                    FilterChip(
                      label: const Text('Search memory'),
                      selected: recallMemory,
                      onSelected: starting
                          ? null
                          : (value) => setState(() => recallMemory = value),
                    ),
                  if (control.provider.local)
                    FilterChip(
                      label: const Text('Agent team'),
                      selected: useTeam,
                      onSelected: starting
                          ? null
                          : (value) => setState(() => useTeam = value),
                    ),
                  FilterChip(
                    selected: useCalculator,
                    onSelected: (value) =>
                        setState(() => useCalculator = value),
                    label: const Text('Calculator'),
                  ),
                  if (Platform.isWindows && canWrite)
                    OutlinedButton.icon(
                      onPressed: _toggleNotepad,
                      icon: Icon(
                        useNotepad ? Icons.check : Icons.edit_note,
                        size: 15,
                      ),
                      label: Text(useNotepad ? 'Notepad allowed' : 'Notepad'),
                    ),
                  if (canWrite)
                    FilterChip(
                      selected: usePaint,
                      onSelected: (value) => setState(() => usePaint = value),
                      label: const Text('Paint'),
                    ),
                  if (Platform.isWindows)
                    OutlinedButton.icon(
                      onPressed: _toggleExplorer,
                      icon: Icon(
                        useExplorer ? Icons.check : Icons.folder_open_outlined,
                        size: 15,
                      ),
                      label: Text(
                        useExplorer ? 'Explorer allowed' : 'File Explorer',
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _choosePrerequisites,
                    icon: const Icon(Icons.account_tree_outlined, size: 15),
                    label: Text(
                      prerequisites.isEmpty
                          ? 'Run after'
                          : '${prerequisites.length} prerequisites',
                    ),
                  ),
                  PopupMenuButton<RunPriority>(
                    tooltip: 'Queue priority',
                    initialValue: priority,
                    onSelected: (value) => setState(() => priority = value),
                    itemBuilder: (_) => [
                      for (final item in RunPriority.values)
                        PopupMenuItem(
                          value: item,
                          child: Text('${item.label} priority'),
                        ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('${priority.label} priority'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const Divider(height: 16),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 10,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Deliverable',
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 9),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      value: !canWrite
                          ? OutputKind.answer.index
                          : outputSelected
                          ? output.index
                          : -1,
                      borderRadius: BorderRadius.circular(9),
                      dropdownColor: context.palette.raised,
                      onChanged: canWrite
                          ? (value) {
                              if (value == null) return;
                              setState(() {
                                outputSelected = value >= 0;
                                output = value < 0
                                    ? OutputKind.answer
                                    : OutputKind.values[value];
                              });
                            }
                          : null,
                      items: [
                        const DropdownMenuItem(
                          value: -1,
                          child: Text('Automatic'),
                        ),
                        for (final kind in OutputKind.values)
                          DropdownMenuItem(
                            value: kind.index,
                            child: Text(kind.label),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              _modelPicker(),
              FilledButton.icon(
                onPressed: starting ? null : _submit,
                icon: const Icon(Icons.play_arrow_rounded, size: 19),
                label: Text(starting ? 'Starting…' : 'Start run'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _modelPicker() {
    final config = control.provider;
    final override = _modelOverride;
    final current = override ?? config.model;
    final label = current.isNotEmpty
        ? current
        : config.kind == ProviderKind.ollama
        ? 'Automatic'
        : 'Choose model';
    final ids = {
      if (config.model.isNotEmpty) config.model,
      if (override != null && override.isNotEmpty) override,
      for (final model in control.models)
        if (model.supportsChat && model.id.isNotEmpty) model.id,
    };
    return PopupMenuButton<Object>(
      tooltip: 'Choose run model',
      enabled: !starting,
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: _ModelOption.settings,
          checked: override == null,
          child: const Text('Use settings default'),
        ),
        if (config.kind == ProviderKind.ollama)
          CheckedPopupMenuItem(
            value: _ModelOption.automatic,
            checked: override == '',
            child: const Text('Automatic routing'),
          ),
        for (final id in ids)
          CheckedPopupMenuItem(
            value: id,
            checked: override == id,
            child: Text(id, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _ModelOption.refresh,
          enabled: !control.discovering,
          child: Text(
            control.discovering ? 'Discovering…' : 'Refresh model list',
          ),
        ),
      ],
      onSelected: (value) async {
        if (value == _ModelOption.refresh) {
          await control.discover();
          if (mounted) {
            _message(
              control.providerError ??
                  '${control.models.length} models discovered.',
            );
          }
          return;
        }
        setState(() {
          _runModel = switch (value) {
            String id => (config.kind, config.endpoint, id),
            _ModelOption.automatic => (config.kind, config.endpoint, ''),
            _ => null,
          };
        });
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Model',
              style: TextStyle(color: context.palette.muted, fontSize: 12),
            ),
            const SizedBox(width: 9),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 156),
              child: Text(label, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 3),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }

  Widget _runtime() {
    final connected = control.models.isNotEmpty;
    final memory = control.metrics['memoryTotal'] as int?;
    final free = control.metrics['memoryFree'] as int?;
    final gpu =
        (control.metrics['gpus'] as List?)?.whereType<Map>().toList() ??
        const [];
    final selected = control.provider.model.isNotEmpty
        ? control.provider.model
        : control.provider.kind == ProviderKind.ollama
        ? 'Automatic routing'
        : 'Choose a model';
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.monitor_heart_outlined,
                color: context.palette.accent,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Runtime',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              StatusTag(
                control.discovering
                    ? 'Checking'
                    : connected
                    ? 'Connected'
                    : 'Disconnected',
                control.discovering
                    ? context.palette.accent
                    : connected
                    ? context.palette.mint
                    : context.palette.amber,
              ),
            ],
          ),
          const SizedBox(height: 12),
          _line('Provider', control.provider.kind.label),
          _line('Default model', selected),
          _line('Discovered models', '${control.models.length}'),
          if (control.store.reviewerConfig case final reviewer?)
            _line(
              'Reviewer',
              reviewer.provider.model.isEmpty
                  ? reviewer.provider.kind.label
                  : reviewer.provider.model,
            ),
          const Divider(height: 17),
          _line(
            'Available RAM',
            memory == null ? '—' : '${fileSize(free)} / ${fileSize(memory)}',
          ),
          if (memory != null && free != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 5),
              child: LinearProgressIndicator(
                value: (1 - free / memory).clamp(0, 1),
                minHeight: 3,
                backgroundColor: context.palette.border,
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          if (gpu.isNotEmpty) _line('GPU', gpu.first['name'].toString()),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => navigate(Area.models),
              icon: const Icon(Icons.arrow_outward, size: 15),
              label: const Text('Manage models'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Text(
          label,
          style: TextStyle(color: context.palette.muted, fontSize: 12),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
        ),
      ],
    ),
  );
}

class _AreaDirectory extends StatelessWidget {
  const _AreaDirectory({
    required this.area,
    required this.sections,
    required this.onSelect,
  });

  final Area area;
  final Map<String, Map<Area, String>> sections;
  final ValueChanged<Area> onSelect;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageTitle(
        area.label,
        area == Area.tools
            ? 'Open a utility or find a workspace tool.'
            : 'Manage your models and workspace.',
      ),
      for (final section in sections.entries) ...[
        const SizedBox(height: 22),
        Text(section.key, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, bounds) {
            final width = bounds.maxWidth >= 620
                ? (bounds.maxWidth - 12) / 2
                : bounds.maxWidth;
            return Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                for (final item in section.value.entries)
                  SizedBox(
                    width: width,
                    child: Panel(
                      padding: EdgeInsets.zero,
                      child: ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 5,
                        ),
                        leading: Icon(
                          item.key.icon,
                          color: context.palette.accent,
                        ),
                        title: Text(item.key.label),
                        subtitle: Text(item.value),
                        trailing: const Icon(Icons.chevron_right, size: 19),
                        onTap: () => onSelect(item.key),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    ],
  );
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.current,
    required this.onSelect,
    required this.compact,
    required this.running,
  });
  final Area current;
  final ValueChanged<Area> onSelect;
  final bool compact;
  final int running;

  @override
  Widget build(BuildContext context) => Container(
    width: compact ? 62 : 207,
    decoration: BoxDecoration(
      color: context.palette.rail,
      border: Border(right: BorderSide(color: context.palette.border)),
    ),
    padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 13),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: compact
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: context.palette.accent,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                Icons.polyline_outlined,
                color: context.palette.onAccent,
                size: 23,
              ),
            ),
            if (!compact) ...[
              const SizedBox(width: 9),
              const Text(
                'Xpozio',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.55,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 24),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              for (final entry in [
                Area.overview,
                Area.runs,
                Area.sources,
                Area.workflows,
                Area.tools,
                Area.settings,
              ])
                _item(context, entry),
            ],
          ),
        ),
        const Divider(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            mainAxisAlignment: compact
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              Icon(
                Icons.memory_rounded,
                color: running > 0
                    ? context.palette.accent
                    : context.palette.faded,
                size: 16,
              ),
              if (!compact) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    running > 0 ? 'Agent working' : 'Agent idle',
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 12,
                    ),
                  ),
                ),
                Text(
                  'v1.0',
                  style: TextStyle(color: context.palette.faded, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );

  Widget _item(BuildContext context, Area entry) {
    final active = entry == current.group;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: ControlHint(
        message: compact ? entry.label : '',
        child: Material(
          color: active ? context.palette.selected : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          child: InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () => onSelect(entry),
            child: Container(
              height: 39,
              padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 9),
              child: Row(
                mainAxisAlignment: compact
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(
                    entry.icon,
                    size: 18,
                    color: active
                        ? context.palette.accent
                        : context.palette.muted,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        entry.label,
                        style: TextStyle(
                          color: active
                              ? context.palette.ink
                              : context.palette.muted,
                          fontSize: 13,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (entry == Area.runs && running > 0)
                      Text(
                        '$running',
                        style: TextStyle(
                          color: context.palette.accent,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
