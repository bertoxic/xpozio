import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/draft_note.dart';
import '../core/providers.dart';
import '../core/runtime.dart';
import '../core/sources.dart';
import '../core/store.dart';
import '../core/transport.dart';
import '../core/types.dart';

String readableError(Object error) => switch (error) {
  RequestFailure value => value.message,
  FormatException value => value.message,
  PlatformException value =>
    value.message ?? 'Windows could not complete the request.',
  _ => 'Unable to complete the request (${error.runtimeType}).',
};

class DraftRefinement {
  DraftRefinement._(this.draft, this.instruction, this._signal);

  final Artifact draft;
  final String instruction;
  StopSignal? _signal;
  RefinedDraft? _note;
  String? _error;

  bool get running => _signal != null;
  RefinedDraft? get note => _note;
  String? get error => _error;
}

typedef DraftNoteGenerator =
    Future<RefinedDraft> Function({
      required Artifact draft,
      required String instruction,
      required ProviderConfig config,
      required StopSignal signal,
      int? availableBytes,
    });

class Controller extends ChangeNotifier {
  Controller(this.store, {DraftNoteGenerator? generateDraftNote})
    : _generateDraftNote = generateDraftNote ?? refineDraftNote {
    provider = store.provider;
    activityOverlayEnabled = store.activityOverlayEnabled;
    agent = AgentRuntime(
      store,
      onChange: update,
      onNotice: (message) {
        notice = (message: message, runId: null);
        notifyListeners();
      },
      availableBytes: () => metrics['memoryFree'] as int?,
    );
    update();
    unawaited(refreshHardware());
    _tick = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(refreshHardware()),
    );
    if (provider.local) unawaited(discover());
    agent.start();
  }

  final Store store;
  late final AgentRuntime agent;
  late final Timer _tick;
  static const _desktop = MethodChannel('xpozio/windows');
  bool _disposed = false;
  StopSignal? _discovery;
  late ProviderConfig provider;
  List<ModelInfo> models = [];
  List<RunRecord> runs = [];
  List<Source> sources = [];
  List<Workflow> workflows = [];
  Json metrics = {};
  bool discovering = false;
  String? providerError;
  ({String message, String? runId})? notice;
  final DraftNoteGenerator _generateDraftNote;
  final _draftRefinements = <String, DraftRefinement>{};
  late bool activityOverlayEnabled;
  String? _formActivity;
  String? _interactiveActivity;
  StopSignal? _interactiveSignal;
  VoidCallback? desktopEmergencyStop;
  String? _visibleActivity;

  void update() {
    if (_disposed) return;
    runs = store.runs();
    sources = store.sources();
    workflows = store.workflows();
    _updateActivity();
    notifyListeners();
  }

  void setFormActivity(String? activity) {
    if (_disposed) return;
    _formActivity = activity;
    _updateActivity();
  }

  void setInteractiveActivity(String? activity, [StopSignal? signal]) {
    if (_disposed) return;
    _interactiveActivity = activity;
    _interactiveSignal = signal;
    _updateActivity();
  }

  void stopInteractive() {
    _interactiveSignal?.stop();
    desktopEmergencyStop?.call();
    final cancelled = _draftRefinements.entries
        .where((entry) => entry.value.running)
        .map((entry) => entry.key)
        .toList();
    for (final id in cancelled) {
      _draftRefinements.remove(id)?._signal?.stop();
    }
    if (cancelled.isNotEmpty) notifyListeners();
  }

  DraftRefinement? draftRefinement(String runId) => _draftRefinements[runId];

  bool get refiningDrafts => _draftRefinements.values.any((job) => job.running);

  bool startDraftRefinement(
    String runId,
    Artifact draft,
    ProviderConfig config,
    String instruction,
  ) {
    if (_disposed || _draftRefinements[runId]?.running == true) return false;
    if (store.run(runId) == null) {
      throw const FormatException('This run is no longer available.');
    }
    final signal = StopSignal();
    final job = DraftRefinement._(draft, instruction, signal);
    _draftRefinements[runId] = job;
    notifyListeners();
    unawaited(_refineDraft(runId, job, config, signal));
    return true;
  }

  Future<void> _refineDraft(
    String runId,
    DraftRefinement job,
    ProviderConfig config,
    StopSignal signal,
  ) async {
    try {
      job._note = await _generateDraftNote(
        draft: job.draft,
        instruction: job.instruction,
        config: config,
        signal: signal,
        availableBytes: metrics['memoryFree'] as int?,
      );
      signal.check();
    } on Interrupted {
      return;
    } catch (error) {
      job._error = readableError(error);
    }
    if (_disposed || !identical(_draftRefinements[runId], job)) return;
    job._signal = null;
    notice = (
      message: job.error == null
          ? 'Refined note is ready.'
          : 'Draft refinement failed.',
      runId: runId,
    );
    notifyListeners();
  }

  void dismissDraftRefinement(String runId) {
    final job = _draftRefinements.remove(runId);
    if (job == null) return;
    job._signal?.stop();
    notifyListeners();
  }

  void toggleActivityOverlay() {
    activityOverlayEnabled = !activityOverlayEnabled;
    store.setActivityOverlay(activityOverlayEnabled);
    _updateActivity();
    notifyListeners();
  }

  void updateWindowAppearance({
    required bool dark,
    required int background,
    required int foreground,
  }) {
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    unawaited(
      _desktop
          .invokeMethod<void>('appearance', [
            dark,
            background & 0xffffff,
            foreground & 0xffffff,
          ])
          .catchError((Object _) {}),
    );
  }

  void _updateActivity() {
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    final next = activityOverlayEnabled
        ? _formActivity ?? _interactiveActivity ?? agent.activity
        : null;
    if (next == _visibleActivity) return;
    _visibleActivity = next;
    unawaited(
      _desktop.invokeMethod<void>('activity', next).catchError((Object _) {}),
    );
  }

  Future<void> discover() async {
    _discovery?.stop();
    final signal = StopSignal();
    _discovery = signal;
    discovering = true;
    providerError = null;
    notifyListeners();
    try {
      final discovered = await providerFor(provider).discover(signal: signal);
      if (_discovery != signal || _disposed) return;
      models = discovered;
      if (models.isEmpty) providerError = 'The provider returned no models.';
    } on Interrupted {
      return;
    } catch (error) {
      if (_discovery != signal || _disposed) return;
      models = [];
      providerError = readableError(error);
    } finally {
      if (_discovery == signal && !_disposed) {
        discovering = false;
        notifyListeners();
      }
    }
  }

  void saveProvider(ProviderConfig config) {
    store.saveProvider(config);
    provider = store.provider;
    models = [];
    unawaited(discover());
  }

  void saveModelSettings(ProviderConfig config) {
    store.saveProvider(config);
    provider = store.provider;
    notifyListeners();
  }

  Future<void> refreshHardware() async {
    try {
      final stats = await _desktop.invokeMapMethod<String, Object?>('metrics');
      if (!_disposed && stats != null) {
        metrics = stats;
        notifyListeners();
      }
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  Future<List<Json>> windows() => _list('windows');
  Future<List<Json>> guideWindows() => _list('guideWindows');

  Future<List<Json>> inspect(int id) => _list('inspect', id);

  Future<List<Json>> guideInspect(Json scope) async {
    final items = await _desktop.invokeListMethod<Object?>(
      'guideInspect',
      scope,
    );
    return (items ?? [])
        .map((item) => Map<String, Object?>.from(item as Map))
        .toList();
  }

  Future<void> guideInput(Json input) =>
      _desktop.invokeMethod<void>('guideInput', input);

  Future<List<Json>> _list(String method, [int? id]) async {
    final rows = await _desktop.invokeListMethod<Object?>(method, id) ?? [];
    return rows.map((item) => Map<String, Object?>.from(item as Map)).toList();
  }

  Future<Uint8List?> capture() => _desktop.invokeMethod<Uint8List>('capture');
  Future<bool> focus(int id) async =>
      await _desktop.invokeMethod<bool>('focus', id) ?? false;
  Future<void> browse(String url) =>
      _desktop.invokeMethod<void>('browse', publicAddress(url).toString());

  @override
  void dispose() {
    if (_visibleActivity != null) {
      unawaited(
        _desktop.invokeMethod<void>('activity').catchError((Object _) {}),
      );
    }
    _disposed = true;
    _interactiveSignal?.stop();
    for (final job in _draftRefinements.values) {
      job._signal?.stop();
    }
    _draftRefinements.clear();
    desktopEmergencyStop = null;
    _tick.cancel();
    _discovery?.stop();
    unawaited(agent.close().whenComplete(store.close));
    super.dispose();
  }
}
