import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'calculator.dart';
import 'task_route.dart';
import 'tool_plugins.dart';
import 'types.dart';
import 'web_services.dart';
import 'workflow_inputs.dart';

class Store {
  Store._(this._db, this.directory, this._lock);

  static Store open({Directory? directory}) {
    final appData =
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final root =
        directory ?? Directory('$appData${Platform.pathSeparator}Xpozio');
    root.createSync(recursive: true);
    final lock = File(
      '${root.path}${Platform.pathSeparator}workspace.lock',
    ).openSync(mode: FileMode.append);
    Database? db;
    try {
      lock.lockSync(FileLock.exclusive, 0, 1);
      db = sqlite3.open(
        '${root.path}${Platform.pathSeparator}workspace.sqlite',
      );
      db.execute(
        'PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; '
        'PRAGMA synchronous = FULL; PRAGMA secure_delete = ON;',
      );
      final store = Store._(db, root, lock);
      store._migrate();
      store._recover();
      return store;
    } catch (_) {
      db?.close();
      lock.closeSync();
      rethrow;
    }
  }

  final Database _db;
  final Directory directory;
  final RandomAccessFile _lock;

  List<HttpToolPlugin> get toolPlugins {
    final row = _db
        .select("SELECT value FROM settings WHERE key = 'tool_plugins'")
        .firstOrNull;
    if (row == null) return [];
    return (jsonDecode(row['value'] as String) as List)
        .map((item) => HttpToolPlugin.fromJson(object(item)))
        .toList();
  }

  void installToolPlugin(HttpToolPlugin plugin) {
    final plugins = toolPlugins;
    if (plugins.any((current) => current.id == plugin.id)) {
      throw const FormatException('This plugin is already installed.');
    }
    if (plugins.length >= 20) {
      throw const FormatException('Remove a plugin before installing another.');
    }
    _saveToolPlugins([...plugins, plugin]);
  }

  void removeToolPlugin(String id) =>
      _saveToolPlugins(toolPlugins.where((plugin) => plugin.id != id));

  void _saveToolPlugins(Iterable<HttpToolPlugin> plugins) => _db.execute(
    "INSERT OR REPLACE INTO settings VALUES ('tool_plugins', ?)",
    [jsonEncode(plugins.map((plugin) => plugin.toJson()).toList())],
  );

  WebServices get webServices {
    final row = _db
        .select("SELECT value FROM settings WHERE key = 'web_services'")
        .firstOrNull;
    return row == null
        ? const WebServices()
        : WebServices.fromJson(object(jsonDecode(row['value'] as String)));
  }

  void saveWebServices(WebServices services) => _db.execute(
    "INSERT OR REPLACE INTO settings VALUES ('web_services', ?)",
    [jsonEncode(services.toJson())],
  );

  ReviewerConfig? get reviewerConfig {
    final row = _db
        .select("SELECT value FROM settings WHERE key = 'reviewer'")
        .firstOrNull;
    return row == null
        ? null
        : ReviewerConfig.fromJson(object(jsonDecode(row['value'] as String)));
  }

  ({int updated, int approvalNeeded}) saveReviewer(
    ReviewerConfig? configuration, {
    String? approvedRun,
  }) => _atomic(() {
    final settings = configuration?.toJson();
    if (settings == null) {
      _db.execute("DELETE FROM settings WHERE key = 'reviewer'");
    } else {
      _db.execute("INSERT OR REPLACE INTO settings VALUES ('reviewer', ?)", [
        jsonEncode(settings),
      ]);
    }
    var updated = 0;
    var approvalNeeded = 0;
    for (final row in _db.select('''
      SELECT * FROM runs WHERE status IN
      ('running', 'queued', 'waitingInput', 'paused', 'failed', 'review', 'saved')
    ''')) {
      final run = RunRecord(row);
      if (!canUpdateRunReviewer(run)) continue;
      final current = run.spec.reviewer;
      if (jsonEncode(current?.toJson()) == jsonEncode(settings)) continue;
      if (configuration != null &&
          reviewerApprovalRequired(run, configuration) &&
          run.id != approvedRun) {
        approvalNeeded++;
        continue;
      }
      _db.execute(
        r"UPDATE runs SET spec = json_set(spec, '$.reviewer', json(?), '$.reviewerRevision', ?, '$.share', json(?)) WHERE id = ?",
        [
          jsonEncode(settings),
          run.spec.reviewerRevision + 1,
          jsonEncode(run.spec.share || configuration?.provider.local == false),
          run.id,
        ],
      );
      _event(
        run.id,
        'reviewer',
        configuration == null
            ? 'Reviewer disabled'
            : 'Reviewer settings updated',
        configuration == null
            ? ''
            : configuration.provider.model.isEmpty
            ? 'Automatic model selection'
            : configuration.provider.model,
      );
      updated++;
    }
    return (updated: updated, approvalNeeded: approvalNeeded);
  });

  bool canUpdateRunReviewer(RunRecord run) =>
      run.spec.launchApp == null &&
      run.spec.installedApp == null &&
      !const {
        RunStatus.completed,
        RunStatus.answered,
        RunStatus.cancelled,
      }.contains(run.status);

  bool reviewerApprovalRequired(RunRecord run, ReviewerConfig reviewer) =>
      !reviewer.provider.local &&
      (!run.spec.share ||
          run.spec.reviewer?.provider.base != reviewer.provider.base);

  // An ongoing tool call can finish with a snapshot taken before Settings saved.
  void _saveRunSpec(String id, Json spec) => _db.execute(
    r'''UPDATE runs SET spec = json_set(json(?),
      '$.reviewer', json_extract(spec, '$.reviewer'),
      '$.reviewerRevision', json_extract(spec, '$.reviewerRevision'),
      '$.share', json(CASE json_extract(spec, '$.share') WHEN 1 THEN 'true' ELSE 'false' END)) WHERE id = ?''',
    [jsonEncode(spec), id],
  );

  void _migrate() {
    final version = _db.userVersion;
    if (version > 6) {
      throw StateError('This workspace requires a newer Xpozio version.');
    }
    if (version == 6) return;
    _atomic(() {
      if (version == 0) {
        _db.execute('''
        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE sources (
          id TEXT PRIMARY KEY, title TEXT NOT NULL, origin TEXT NOT NULL,
          kind TEXT NOT NULL, content TEXT NOT NULL, size INTEGER NOT NULL,
          created INTEGER NOT NULL
        );
        CREATE VIRTUAL TABLE source_search USING fts5(
          title, content, content='sources', content_rowid='rowid',
          tokenize='unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER source_added AFTER INSERT ON sources BEGIN
          INSERT INTO source_search(rowid, title, content)
          VALUES (new.rowid, new.title, new.content);
        END;
        CREATE TRIGGER source_deleted AFTER DELETE ON sources BEGIN
          INSERT INTO source_search(source_search, rowid, title, content)
          VALUES ('delete', old.rowid, old.title, old.content);
        END;
        CREATE TABLE runs (
          id TEXT PRIMARY KEY, spec TEXT NOT NULL, status TEXT NOT NULL,
          created INTEGER NOT NULL, step INTEGER NOT NULL DEFAULT 0,
          summary TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT ''
        );
        CREATE TABLE run_scope (
          run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          source_id TEXT NOT NULL, PRIMARY KEY (run_id, source_id)
        );
        CREATE TABLE events (
          seq INTEGER PRIMARY KEY, run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          kind TEXT NOT NULL, title TEXT NOT NULL, detail TEXT NOT NULL, created INTEGER NOT NULL
        );
        CREATE INDEX events_run ON events(run_id, seq);
        CREATE TABLE observations (
          run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          step INTEGER NOT NULL, fingerprint TEXT NOT NULL, result TEXT NOT NULL,
          PRIMARY KEY(run_id, step)
        );
        CREATE TABLE evidence (
          run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          source_id TEXT NOT NULL, PRIMARY KEY(run_id, source_id)
        );
        CREATE TABLE artifacts (
          run_id TEXT PRIMARY KEY REFERENCES runs(id) ON DELETE CASCADE,
          title TEXT NOT NULL, body TEXT NOT NULL, kind TEXT NOT NULL,
          evidence TEXT NOT NULL
        );
        CREATE TABLE workflows (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, spec TEXT NOT NULL,
          due INTEGER, interval_minutes INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX runs_status ON runs(status, created);
        CREATE INDEX workflow_due ON workflows(due);
      ''');
      }
      if (version < 2) {
        _db.execute('''
        CREATE TABLE workflow_revisions (
          workflow_id TEXT NOT NULL REFERENCES workflows(id) ON DELETE CASCADE,
          revision INTEGER NOT NULL, name TEXT NOT NULL, spec TEXT NOT NULL,
          created INTEGER NOT NULL, PRIMARY KEY (workflow_id, revision)
        );
      ''');
        _db.execute(
          '''
        INSERT INTO workflow_revisions (workflow_id, revision, name, spec, created)
        SELECT id, 1, name, spec, ? FROM workflows
      ''',
          [_now],
        );
      }
      if (version < 3) {
        _db.execute('''
        CREATE TABLE memories (
          id TEXT PRIMARY KEY, title TEXT NOT NULL, content TEXT NOT NULL,
          origin TEXT NOT NULL, updated INTEGER NOT NULL, embedding BLOB
        );
        CREATE INDEX memories_updated ON memories(updated DESC);
      ''');
      }
      if (version < 4) {
        _db.execute('''
        CREATE TABLE run_questions (
          id TEXT PRIMARY KEY,
          run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          kind TEXT NOT NULL, prompt TEXT NOT NULL, choices TEXT NOT NULL,
          answer TEXT, target TEXT
        );
        CREATE INDEX run_questions_run ON run_questions(run_id);
        CREATE UNIQUE INDEX run_question_pending ON run_questions(run_id)
          WHERE answer IS NULL;
      ''');
        _db.execute('''
        UPDATE events SET detail = (
          SELECT runs.summary FROM runs WHERE runs.id = events.run_id
        )
        WHERE title IN ('Answer provided', 'Run completed', 'Objective needs review')
          AND length(detail) >= 649
          AND seq = (SELECT max(last.seq) FROM events last WHERE last.run_id = events.run_id)
          AND EXISTS (SELECT 1 FROM runs WHERE runs.id = events.run_id
            AND length(runs.summary) > length(events.detail)
            AND substr(runs.summary, 1, length(events.detail)) = events.detail)
      ''');
      }
      if (version < 5) {
        _db.execute('''
        CREATE TABLE unavailable_pages (
          run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          url TEXT NOT NULL, status INTEGER, reason TEXT NOT NULL,
          PRIMARY KEY (run_id, url)
        );
      ''');
      }
      _db.execute('''
        CREATE TABLE run_reviews (
          run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
          review_key TEXT NOT NULL, phase TEXT NOT NULL, result TEXT NOT NULL,
          PRIMARY KEY (run_id, review_key)
        );
      ''');
      _db.userVersion = 6;
    });
  }

  T _atomic<T>(T Function() operation) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = operation();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;

  void _recover() => _atomic(() {
    for (final row in _db.select(
      "SELECT id FROM runs WHERE status = 'running'",
    )) {
      final id = row['id'] as String;
      _db.execute("UPDATE runs SET status = 'paused' WHERE id = ?", [id]);
      _event(
        id,
        'state',
        'Recovered checkpoint',
        'Resume to continue from the last recorded action.',
      );
    }
  });

  void close() {
    _db.close();
    _lock.closeSync();
  }

  ProviderConfig get provider {
    final rows = _db.select(
      "SELECT value FROM settings WHERE key = 'provider'",
    );
    return rows.isEmpty
        ? const ProviderConfig()
        : ProviderConfig.fromJson(
            object(jsonDecode(rows.first['value'] as String)),
          );
  }

  void saveProvider(ProviderConfig config) => _db.execute(
    "INSERT OR REPLACE INTO settings VALUES ('provider', ?)",
    [jsonEncode(config.toJson())],
  );

  bool get workerModelFallbackEnabled => _db
      .select("SELECT 1 FROM settings WHERE key = 'worker_model_fallback'")
      .isNotEmpty;

  void setWorkerModelFallback(bool enabled) {
    if (enabled) {
      _db.execute(
        "INSERT OR IGNORE INTO settings VALUES ('worker_model_fallback', '1')",
      );
    } else {
      _db.execute("DELETE FROM settings WHERE key = 'worker_model_fallback'");
    }
  }

  RunRecord syncWorkerContext(RunRecord run) {
    final worker = run.spec.provider;
    if (worker.kind != ProviderKind.ollama) return run;
    final saved = _db.select(
      "SELECT value FROM settings WHERE key = 'provider'",
    );
    if (saved.isEmpty) return run;
    final configured = ProviderConfig.fromJson(
      object(jsonDecode(saved.first['value'] as String)),
    );
    if (configured.kind != ProviderKind.ollama ||
        configured.base != worker.base ||
        (configured.contextTokens == worker.contextTokens &&
            configured.modelContextTokens.length ==
                worker.modelContextTokens.length &&
            configured.modelContextTokens.entries.every(
              (entry) => worker.modelContextTokens[entry.key] == entry.value,
            ))) {
      return run;
    }
    final provider = worker.toJson()
      ..remove('contextTokens')
      ..remove('modelContextTokens');
    if (configured.contextTokens case final tokens?) {
      provider['contextTokens'] = tokens;
    }
    if (configured.modelContextTokens.isNotEmpty) {
      provider['modelContextTokens'] = configured.modelContextTokens;
    }
    final spec = run.spec.toJson()..['provider'] = provider;
    _saveRunSpec(run.id, spec);
    return this.run(run.id)!;
  }

  String? get appearance =>
      _db
              .select("SELECT value FROM settings WHERE key = 'appearance'")
              .firstOrNull?['value']
          as String?;

  void setAppearance(String value) => _db.execute(
    "INSERT OR REPLACE INTO settings VALUES ('appearance', ?)",
    [value],
  );

  Set<String> get disabledModelTools {
    final row = _db
        .select("SELECT value FROM settings WHERE key = 'disabled_model_tools'")
        .firstOrNull;
    return row == null
        ? {}
        : (jsonDecode(row['value'] as String) as List)
              .whereType<String>()
              .toSet();
  }

  void setModelToolEnabled(String id, bool enabled) => _atomic(() {
    final current = disabledModelTools;
    if (enabled) {
      current.remove(id);
    } else {
      current.add(id);
    }
    _db.execute(
      "INSERT OR REPLACE INTO settings VALUES ('disabled_model_tools', ?)",
      [jsonEncode(current.toList()..sort())],
    );
  });

  bool get activityOverlayEnabled => _db
      .select("SELECT 1 FROM settings WHERE key = 'activity_overlay_off'")
      .isEmpty;

  void setActivityOverlay(bool enabled) {
    if (enabled) {
      _db.execute("DELETE FROM settings WHERE key = 'activity_overlay_off'");
    } else {
      _db.execute(
        "INSERT OR REPLACE INTO settings VALUES ('activity_overlay_off', '1')",
      );
    }
  }

  bool get schedulesPaused => _db
      .select("SELECT 1 FROM settings WHERE key = 'schedules_paused'")
      .isNotEmpty;

  void emergencyPause() => _atomic(() {
    _db.execute(
      "INSERT OR REPLACE INTO settings VALUES ('schedules_paused', '1')",
    );
    for (final row in _db.select(
      "SELECT id FROM runs WHERE status = 'queued'",
    )) {
      final id = row['id'] as String;
      _setStatus(id, RunStatus.paused, 'Paused by the emergency stop.');
      _event(id, 'state', 'Emergency stop', 'Queued run paused.');
    }
  });

  void resumeSchedules() =>
      _db.execute("DELETE FROM settings WHERE key = 'schedules_paused'");

  List<Source> sources() => _db
      .select(
        'SELECT id, title, origin, kind, created, size FROM sources ORDER BY created DESC, rowid DESC',
      )
      .map(Source.new)
      .toList();

  List<Json> memories() => _db
      .select('SELECT * FROM memories ORDER BY updated DESC, rowid DESC')
      .map(Json.of)
      .toList();

  String saveMemory({
    String? id,
    required String title,
    required String content,
    required String origin,
    Uint8List? embedding,
  }) => _atomic(() {
    final entry = id ?? makeId();
    if (id == null &&
        _db.select('SELECT count(*) AS n FROM memories').single['n'] as int >=
            1000) {
      throw const FormatException(
        'The workspace stores up to 1,000 memory notes.',
      );
    }
    final name = redact(
      requiredText({'title': title}, 'title', max: maxMemoryTitleChars),
    );
    final body = redact(
      requiredText(
        {'content': content},
        'content',
        max: maxMemoryContentChars,
        multiline: true,
      ),
    );
    final source = redact(requiredText({'origin': origin}, 'origin', max: 180));
    _db.execute(
      '''
      INSERT INTO memories VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET title=excluded.title, content=excluded.content,
        origin=excluded.origin, updated=excluded.updated, embedding=excluded.embedding
    ''',
      [entry, name, body, source, _now, embedding],
    );
    return entry;
  });

  void storeMemoryEmbedding(String id, int updated, Uint8List embedding) =>
      _db.execute(
        'UPDATE memories SET embedding = ? WHERE id = ? AND updated = ?',
        [embedding, id, updated],
      );

  void deleteMemory(String id) =>
      _db.execute('DELETE FROM memories WHERE id = ?', [id]);

  String addSource({
    required String title,
    required String origin,
    required String kind,
    required String content,
  }) {
    final value = redact(content.trim());
    if (value.isEmpty || value.length > 180000 || value.contains('\u0000')) {
      throw const FormatException(
        'Choose a text source with 1 to 180,000 characters.',
      );
    }
    final safeTitle = redact(clip(title.trim(), 180));
    final safeOrigin = redact(clip(origin.trim(), 1000));
    final existing = _db.select(
      'SELECT id FROM sources WHERE title = ? AND origin = ? AND content = ?',
      [safeTitle, safeOrigin, value],
    );
    if (existing.isNotEmpty) return existing.first['id'] as String;
    final id = makeId();
    _db.execute('INSERT INTO sources VALUES (?, ?, ?, ?, ?, ?, ?)', [
      id,
      safeTitle,
      safeOrigin,
      kind,
      value,
      value.length,
      _now,
    ]);
    return id;
  }

  void deleteSource(String id) => deleteSources([id]);

  int deleteSources(Iterable<String> ids) => _atomic(() {
    const selectedIds = 'SELECT value FROM json_each(?)';
    final existing = _db.select(
      'SELECT id FROM sources WHERE id IN ($selectedIds)',
      [jsonEncode(ids.toSet().toList())],
    );
    if (existing.isEmpty) return 0;
    final selected = jsonEncode(existing.map((row) => row['id']).toList());
    const affectedRuns =
        'SELECT run_id FROM run_scope WHERE source_id IN ($selectedIds)';
    _db.execute('DELETE FROM sources WHERE id IN ($selectedIds)', [selected]);
    _db.execute('DELETE FROM evidence WHERE source_id IN ($selectedIds)', [
      selected,
    ]);
    _db.execute('DELETE FROM observations WHERE run_id IN ($affectedRuns)', [
      selected,
    ]);
    _db.execute('DELETE FROM run_reviews WHERE run_id IN ($affectedRuns)', [
      selected,
    ]);
    for (final row in _db.select(
      "SELECT id AS run_id FROM runs WHERE id IN ($affectedRuns) "
      "AND status IN ('queued', 'paused', 'waitingInput')",
      [selected],
    )) {
      final runId = row['run_id'] as String;
      _setStatus(
        runId,
        RunStatus.cancelled,
        'A source was removed from its scope.',
      );
      _event(runId, 'state', 'Source scope revoked', '');
    }
    return existing.length;
  });

  String? sourceText(String id) {
    final rows = _db.select('SELECT content FROM sources WHERE id = ?', [id]);
    return rows.isEmpty ? null : rows.first['content'] as String;
  }

  List<Json> scopedSources(String runId, {bool includeArchived = false}) => _db
      .select(
        r'''
    SELECT s.id, s.title, s.origin, s.kind, s.size FROM run_scope r
    JOIN sources s ON s.id = r.source_id JOIN runs task ON task.id = r.run_id
    WHERE r.run_id = ? AND (? OR s.id IN (SELECT value FROM json_each(task.spec, '$.sourceIds')))
    ORDER BY r.rowid
  ''',
        [runId, includeArchived ? 1 : 0],
      )
      .map(Json.of)
      .toList();

  String attachToolSource(
    RunRecord run, {
    required String title,
    required String origin,
    required String kind,
    required String content,
    required String event,
    List<String>? approvedLinks,
    ResearchRequest? searchScope,
    bool appendApprovedLinks = false,
    String? browserOrigin,
    String? desktopAction,
    bool rotateResearch = false,
  }) => _atomic(() {
    final verifiedDesktop =
        kind == 'desktop' &&
        ((desktopAction == 'write_notepad' &&
                run.spec.notepad &&
                run.spec.canWrite &&
                origin == 'Microsoft Notepad') ||
            (desktopAction == calculatorAction &&
                run.spec.calculator &&
                origin == calculatorOrigin));
    final limit = verifiedDesktop
        ? maxRunSourcesWithDesktopEvidence
        : maxRunSources;
    final id = addSource(
      title: title,
      origin: origin,
      kind: kind,
      content: content,
    );
    final active = run.spec.sourceIds.toSet();
    final archived = <Object?>[];
    if (active.length >= limit && !active.contains(id)) {
      if (rotateResearch && kind == 'web') {
        final observed = evidence(run.id);
        for (final row in scopedSources(run.id)) {
          final previousId = row['id'];
          if (row['kind'] != 'web' || !observed.contains(previousId)) continue;
          active.remove(previousId);
          archived.add(row['title']);
          if (active.length < limit) break;
        }
      }
      if (active.length >= limit) {
        throw const FormatException('This run has reached its source limit.');
      }
    }
    final updated = run.spec.toJson()..['sourceIds'] = {...active, id}.toList();
    if (approvedLinks != null) {
      updated.remove('research');
      updated['researchLinks'] = appendApprovedLinks
          ? (rotateResearch
                    ? {...approvedLinks, ...run.spec.researchLinks}
                    : {...run.spec.researchLinks, ...approvedLinks})
                .take(24)
                .toList()
          : approvedLinks;
    }
    if (searchScope != null) updated['searchScope'] = searchScope.toJson();
    if (browserOrigin != null) updated['browserOrigin'] = browserOrigin;
    _db.execute('INSERT OR IGNORE INTO run_scope VALUES (?, ?)', [run.id, id]);
    _saveRunSpec(run.id, updated);
    _event(run.id, 'tool', event, title);
    if (archived.isNotEmpty) {
      _event(run.id, 'tool', 'Rotated web sources', archived.join('\n'));
    }
    return id;
  });

  List<Json> searchSources(String runId, String query) {
    final tokens = RegExp(
      r'[\p{L}\p{N}]+',
      unicode: true,
    ).allMatches(query).take(10).map((match) => '"${match[0]}"').toSet();
    if (tokens.isEmpty) {
      throw const FormatException('Search needs searchable words.');
    }
    return _db
        .select(
          r'''
      SELECT s.id, s.title, snippet(source_search, 1, '', '', ' … ', 24) AS excerpt
      FROM source_search JOIN sources s ON s.rowid = source_search.rowid
      JOIN run_scope r ON r.source_id = s.id
      WHERE r.run_id = ? AND source_search MATCH ?
      ORDER BY rank LIMIT 8
    ''',
          [runId, tokens.join(' OR ')],
        )
        .map(Json.of)
        .toList();
  }

  String enqueue(RunSpec spec, {String? workflow}) =>
      _atomic(() => _enqueue(spec, workflow: workflow));

  String _enqueue(RunSpec spec, {String? workflow, bool carryScope = false}) {
    final launch = spec.launchApp != null || spec.installedApp != null;
    if (spec.toolPluginIds.isNotEmpty &&
        (launch ||
            spec.webDisabled ||
            spec.toolPluginIds.length > 3 ||
            spec.toolPluginIds.toSet().length != spec.toolPluginIds.length ||
            !toolPlugins
                .map((plugin) => plugin.id)
                .toSet()
                .containsAll(spec.toolPluginIds))) {
      throw const FormatException(
        'Review the selected tool plugins before starting the run.',
      );
    }
    if (spec.maxSteps < 4 ||
        spec.maxSteps > 64 ||
        spec.sourceIds.length >
            (carryScope ? maxRunSourcesWithDesktopEvidence : maxRunSources) ||
        (spec.research != null && spec.sourceIds.length >= 12) ||
        spec.sourceIds.toSet().length != spec.sourceIds.length ||
        (spec.team && (!spec.provider.local || launch)) ||
        (spec.launchApp != null && spec.installedApp != null) ||
        (launch &&
            (!spec.provider.local ||
                spec.output != OutputKind.answer ||
                spec.research != null)) ||
        ((!spec.provider.local || spec.reviewer?.provider.local == false) &&
            !spec.share) ||
        (!spec.canWrite && (spec.output != OutputKind.answer || spec.paint))) {
      throw const FormatException(
        'Review the run limits, operator permissions, and data-sharing settings.',
      );
    }
    for (final id in spec.sourceIds) {
      if (_db.select('SELECT id FROM sources WHERE id = ?', [id]).isEmpty) {
        throw const FormatException(
          'A selected source was removed. Update the scope before running.',
        );
      }
    }
    if (spec.prerequisites.length > 8 ||
        spec.prerequisites.toSet().length != spec.prerequisites.length) {
      throw const FormatException(
        'Select up to eight distinct prerequisite runs.',
      );
    }
    if (spec.includePrerequisiteOutputs &&
        (launch ||
            spec.prerequisites.isEmpty ||
            spec.sourceIds.length +
                    spec.prerequisites.length +
                    (spec.research == null ? 0 : 1) >
                maxRunSources)) {
      throw const FormatException(
        'Leave a source slot for each prerequisite result.',
      );
    }
    for (final id in spec.prerequisites) {
      final prerequisite = run(id);
      if (prerequisite == null ||
          {
            RunStatus.failed,
            RunStatus.cancelled,
            RunStatus.review,
          }.contains(prerequisite.status)) {
        throw const FormatException(
          'An approved prerequisite is missing or did not complete.',
        );
      }
    }
    final id = makeId();
    _db.execute(
      'INSERT INTO runs(id, spec, status, created) VALUES (?, ?, ?, ?)',
      [
        id,
        jsonEncode(
          spec.toJson()
            ..remove('checkpointReview')
            ..remove('reviewerRevision')
            ..remove('prerequisiteOutputIds'),
        ),
        RunStatus.queued.name,
        _now,
      ],
    );
    for (final source in spec.sourceIds) {
      _db.execute('INSERT INTO run_scope VALUES (?, ?)', [id, source]);
    }
    _event(
      id,
      'state',
      'Objective queued',
      workflow == null
          ? '${spec.sourceIds.length} sources selected · ${spec.priority.label} priority'
          : 'Workflow · ${redact(workflow)} · ${spec.priority.label} priority',
    );
    return id;
  }

  RunRecord importPrerequisiteOutputs(RunRecord current) {
    if (!current.spec.includePrerequisiteOutputs ||
        current.spec.prerequisiteOutputIds.isNotEmpty) {
      return current;
    }
    return _atomic(() {
      final runId = current.id;
      final record = run(runId)!;
      if (record.spec.prerequisiteOutputIds.isNotEmpty) return record;
      final imported = <String>{};
      for (final id in record.spec.prerequisites) {
        final prior = run(id);
        if (prior == null || !prior.status.hasResult) {
          throw const FormatException('A prerequisite result is unavailable.');
        }
        final deliverable = artifact(id);
        final content = deliverable?.body ?? prior.summary;
        if (content.trim().isEmpty) {
          throw const FormatException(
            'A prerequisite finished without a result to pass on.',
          );
        }
        imported.add(
          addSource(
            title: deliverable?.title ?? clip(prior.spec.objective, 160),
            origin: 'Prerequisite run $id',
            kind: 'run',
            content: content,
          ),
        );
      }
      final ids = {...record.spec.sourceIds, ...imported};
      if (ids.length + (record.spec.research == null ? 0 : 1) > maxRunSources) {
        throw const FormatException(
          'There are too many sources to import the prerequisite results.',
        );
      }
      for (final id in imported) {
        _db.execute('INSERT OR IGNORE INTO run_scope VALUES (?, ?)', [
          runId,
          id,
        ]);
        _db.execute('INSERT OR IGNORE INTO evidence VALUES (?, ?)', [
          runId,
          id,
        ]);
      }
      final spec = record.spec.toJson()
        ..['sourceIds'] = ids.toList()
        ..['prerequisiteOutputIds'] = imported.toList();
      _saveRunSpec(runId, spec);
      _event(
        runId,
        'tool',
        'Prerequisite results received',
        '${imported.length} result snapshots added to this run.',
      );
      return run(runId)!;
    });
  }

  bool hasRunData(RunRecord run) =>
      run.spec.sourceIds.isNotEmpty && scopedSources(run.id).isNotEmpty ||
      artifact(run.id) != null ||
      run.status == RunStatus.answered && run.summary.trim().isNotEmpty ||
      previousAnswer(run.id) != null ||
      observations(run.id).any(
        (item) => const {'update_draft', 'edit_draft'}.contains(item['action']),
      );

  bool canDirectRun(RunRecord run) =>
      (run.status == RunStatus.running ||
          run.status == RunStatus.queued ||
          !run.spec.concluding &&
              const {
                RunStatus.paused,
                RunStatus.review,
                RunStatus.failed,
                RunStatus.answered,
                RunStatus.completed,
                RunStatus.saved,
              }.contains(run.status) &&
              hasRunData(run) &&
              scopedSources(run.id).length == run.spec.sourceIds.length) &&
      run.spec.launchApp == null &&
      run.spec.installedApp == null &&
      pendingQuestion(run.id) == null;

  void queueRunDirection(String id, String text, {required bool writeReport}) =>
      _atomic(() {
        final current = run(id);
        if (current == null || !canDirectRun(current)) {
          throw const FormatException(
            'The run has stopped. Open its latest checkpoint to continue.',
          );
        }
        if (writeReport && (!current.spec.canWrite || !hasRunData(current))) {
          throw const FormatException(
            'Wait for some findings and enable report writing for this run.',
          );
        }
        final direction = redact(
          requiredText(
            {'direction': text},
            'direction',
            max: 1800,
            multiline: true,
          ),
        );
        _event(
          id,
          writeReport ? 'direction_write' : 'direction',
          writeReport ? 'Write report now requested' : 'Direction from you',
          direction,
        );
        if (current.status != RunStatus.running &&
            current.status != RunStatus.queued) {
          _queueContinuation(current, 'Continuation queued');
        }
      });

  void queueContinuation(RunRecord run, {ResearchRequest? restoreWebSearch}) =>
      _atomic(() {
        if (restoreWebSearch != null) {
          final spec = run.spec.toJson()
            ..remove('webDisabled')
            ..['searchScope'] = restoreWebSearch.toJson();
          _saveRunSpec(run.id, spec);
          _event(
            run.id,
            'state',
            'Web research resumed',
            restoreWebSearch.input,
          );
          run = this.run(run.id)!;
        }
        _queueContinuation(run, 'Checkpoint queued');
      });

  void queueCheckpointInputs(
    String id, {
    required Iterable<String> sourceIds,
    ResearchRequest? research,
    required bool visible,
    required bool share,
  }) => _atomic(() {
    final current = run(id);
    if (current == null ||
        checkpointReviewBlock(current) != null ||
        current.spec.concluding ||
        pendingQuestion(id) != null) {
      throw const FormatException(
        'The checkpoint is unavailable. Open its latest state.',
      );
    }
    final additions = sourceIds.toSet().difference(
      current.spec.sourceIds.toSet(),
    );
    if (additions.isEmpty && research == null) {
      throw const FormatException(
        'Choose a new source or approve web research.',
      );
    }
    if (research != null && current.spec.webDisabled) {
      throw const FormatException(
        'Web research is disabled for this run. Choose a saved source.',
      );
    }
    if ((!current.spec.provider.local ||
            current.spec.reviewer?.provider.local == false) &&
        !share) {
      throw const FormatException(
        'Approve sharing the new research inputs with the model provider.',
      );
    }
    final ids = {...current.spec.sourceIds, ...additions};
    if (ids.length + (research == null ? 0 : 1) > maxRunSources) {
      throw const FormatException(
        'The new research inputs exceed this run’s source limit.',
      );
    }
    for (final source in additions) {
      if (sourceText(source) == null) {
        throw const FormatException(
          'A selected source was removed. Choose sources again.',
        );
      }
      _db.execute('INSERT OR IGNORE INTO run_scope VALUES (?, ?)', [
        id,
        source,
      ]);
    }
    final spec = current.spec.toJson()..['sourceIds'] = ids.toList();
    if (research != null) {
      spec['research'] = research.toJson();
      if (visible) spec['visibleResearch'] = true;
    }
    _saveRunSpec(id, spec);
    _event(
      id,
      'state',
      'Research inputs approved',
      [
        if (additions.isNotEmpty) '${additions.length} saved sources added',
        if (research != null) research.kind.label,
      ].join(' · '),
    );
    _queueContinuation(run(id)!, 'Checkpoint queued');
  });

  RunRecord grantResearchActions(RunRecord run) => _atomic(() {
    final limit = run.step + run.spec.maxSteps;
    final spec = run.spec.toJson()..['directionLimit'] = limit;
    _saveRunSpec(run.id, spec);
    _event(
      run.id,
      'state',
      'Research continued',
      '${run.spec.maxSteps} more actions for the approved research.',
    );
    return this.run(run.id)!;
  });

  void _queueContinuation(RunRecord run, String title) {
    if (run.step >= run.spec.stepLimit) {
      final spec = run.spec.toJson()
        ..['directionLimit'] = run.step + run.spec.maxSteps;
      _saveRunSpec(run.id, spec);
    }
    _setStatus(run.id, RunStatus.queued, '');
    _event(run.id, 'state', title, 'Continuing from checkpoint ${run.step}.');
  }

  List<RunDirection> recentRunDirections(String id) => _db
      .select(
        '''
    SELECT seq, kind, detail FROM events
    WHERE run_id = ? AND kind IN ('direction', 'direction_write')
    ORDER BY seq DESC LIMIT 8
    ''',
        [id],
      )
      .reversed
      .map(
        (row) => (
          sequence: row['seq'] as int,
          text: row['detail'] as String,
          writeReport: row['kind'] == 'direction_write',
        ),
      )
      .toList();

  bool hasPendingDirections(String id) => _db
      .select(
        '''
    SELECT 1 FROM events
    WHERE run_id = ? AND kind IN ('direction', 'direction_write')
      AND seq > COALESCE(
        (SELECT max(seq) FROM events WHERE run_id = ? AND kind = 'direction_picked_up'), 0
      )
    LIMIT 1
    ''',
        [id, id],
      )
      .isNotEmpty;

  bool artifactPredatesDirections(String id) => _db
      .select(
        '''
    SELECT 1 FROM events
    WHERE run_id = ? AND kind = 'direction_picked_up'
      AND seq > COALESCE(
        (SELECT max(seq) FROM events
         WHERE run_id = ? AND kind = 'tool' AND title = 'Saved deliverable'), 0
      )
    LIMIT 1
    ''',
        [id, id],
      )
      .isNotEmpty;

  bool receivedInputAfterDraft(String id) => _db
      .select(
        '''
    SELECT 1 FROM events
    WHERE run_id = ? AND (kind = 'direction_picked_up' OR title = 'Reply received')
      AND seq > COALESCE((SELECT max(seq) FROM events
        WHERE run_id = ? AND kind = 'tool' AND title IN ('Working draft updated', 'Working draft edited')), 0)
    LIMIT 1
    ''',
        [id, id],
      )
      .isNotEmpty;

  RunRecord? pickUpDirections(String id) {
    if (!hasPendingDirections(id)) return null;
    return _atomic(() {
      final current = run(id)!;
      final writeReport = _db
          .select(
            '''
        SELECT 1 FROM events
        WHERE run_id = ? AND kind = 'direction_write'
          AND seq > COALESCE(
            (SELECT max(seq) FROM events WHERE run_id = ? AND kind = 'direction_picked_up'), 0
          )
        LIMIT 1
        ''',
            [id, id],
          )
          .isNotEmpty;
      final spec = current.spec.toJson();
      if (writeReport) {
        spec['output'] = OutputKind.markdown.name;
        spec['inferOutput'] = false;
        _configureConclusion(spec, current);
      } else if (current.step >= current.spec.stepLimit) {
        spec['directionLimit'] = current.step + 3;
      }
      _saveRunSpec(id, spec);
      _event(
        id,
        'direction_picked_up',
        'Direction picked up',
        writeReport
            ? 'Writing with the evidence at checkpoint ${current.step}.'
            : 'Continuing from checkpoint ${current.step}.',
      );
      return run(id)!;
    });
  }

  void _configureConclusion(Json spec, RunRecord current) {
    spec['conclusionLimit'] = current.step + 6;
    spec['webDisabled'] = true;
    spec.remove('research');
  }

  bool requestConclusion(String id, {required bool active}) => _atomic(() {
    final current = run(id);
    if (current == null ||
        current.spec.concluding ||
        current.spec.launchApp != null ||
        current.spec.installedApp != null ||
        !const {
          RunStatus.running,
          RunStatus.queued,
          RunStatus.paused,
          RunStatus.waitingInput,
          RunStatus.review,
          RunStatus.failed,
        }.contains(current.status) ||
        !hasRunData(current)) {
      throw const FormatException(
        'This run has no checkpoint that can be wrapped up.',
      );
    }
    final question = pendingQuestion(id);
    if (question != null && question.kind != RunQuestionKind.clarification) {
      throw const FormatException(
        'This run is waiting for a website or application decision.',
      );
    }
    if (question != null) {
      _db.execute('DELETE FROM run_questions WHERE id = ? AND answer IS NULL', [
        question.id,
      ]);
    }
    final spec = current.spec.toJson();
    _configureConclusion(spec, current);
    _saveRunSpec(id, spec);
    final interrupt = active && current.status == RunStatus.running;
    if (!interrupt) _setStatus(id, RunStatus.queued, '');
    _event(
      id,
      'state',
      'Wrap-up requested',
      'Finishing with the sources already in this run.',
    );
    return interrupt;
  });

  String enqueueEvidenceFollowUp(
    String parentId,
    String objective,
    OutputKind output, {
    required bool share,
    required bool notepad,
    required bool calculator,
    Artifact? draft,
  }) => _atomic(() {
    final parent = run(parentId);
    if (parent == null || !hasRunData(parent)) {
      throw const FormatException('This run has no available data to reuse.');
    }
    final scope = scopedSources(parentId);
    final observed = evidence(parentId);
    final ids = scope.map((source) => source['id'] as String).toList();
    final previous = artifact(parentId) ?? draft;
    final priorText =
        previous?.body ??
        previousAnswer(parentId) ??
        (parent.status == RunStatus.answered ? parent.summary : null);
    if (priorText != null &&
        priorText.trim().isNotEmpty &&
        ids.length < maxRunSourcesWithDesktopEvidence) {
      final previousId = addSource(
        title: previous?.title ?? 'Previous run answer',
        origin: 'Previous run output',
        kind: 'run',
        content: priorText,
      );
      ids.add(previousId);
      observed.add(previousId);
    }
    final id = _enqueue(
      RunSpec(
        objective: objective,
        sourceIds: ids.toSet().toList(),
        output: output,
        provider: parent.spec.provider,
        reviewer: parent.spec.reviewer,
        canWrite: parent.spec.canWrite,
        share: share,
        webDisabled: true,
        inferOutput: false,
        notepad: notepad,
        calculator: calculator,
        evidenceParent: parentId,
      ),
      carryScope: true,
    );
    final carryIds = {
      ...ids,
      for (final source in scopedSources(parentId, includeArchived: true))
        source['id'] as String,
    };
    for (final source in carryIds) {
      _db.execute('INSERT OR IGNORE INTO run_scope VALUES (?, ?)', [
        id,
        source,
      ]);
      if (!observed.contains(source)) continue;
      _db.execute('INSERT INTO evidence VALUES (?, ?)', [id, source]);
    }
    _event(
      id,
      'state',
      'Gathered data reused',
      'Sources carried over from ${parent.spec.objective}',
    );
    _event(parentId, 'state', 'Follow-up queued from gathered data', objective);
    return id;
  });

  List<RunRecord> runs() => _db
      .select('SELECT * FROM runs ORDER BY created DESC, rowid DESC LIMIT 250')
      .map(RunRecord.new)
      .toList();

  List<RunRecord> get queued => _db
      .select(r'''
        SELECT task.* FROM runs task
        WHERE task.status = 'queued' AND NOT EXISTS (
          SELECT 1 FROM json_each(json_extract(task.spec, '$.prerequisites')) needs
          LEFT JOIN runs prerequisite ON prerequisite.id = needs.value
          WHERE prerequisite.id IS NULL OR prerequisite.status NOT IN ('completed', 'saved', 'answered')
        )
        ORDER BY CASE json_extract(task.spec, '$.priority')
          WHEN 'high' THEN 0 WHEN 'low' THEN 2 ELSE 1 END,
          task.created, task.rowid LIMIT 1
      ''')
      .map(RunRecord.new)
      .toList();

  bool setRunPriority(String id, RunPriority priority) => _atomic(() {
    final current = run(id);
    if (current == null ||
        (current.status != RunStatus.queued &&
            current.status != RunStatus.paused) ||
        current.spec.priority == priority) {
      return false;
    }
    _db.execute(
      r"UPDATE runs SET spec = json_set(spec, '$.priority', ?) WHERE id = ?",
      [priority.name, id],
    );
    _event(id, 'state', 'Priority changed', '${priority.label} priority');
    return true;
  });

  String? checkpointReviewBlock(RunRecord task) {
    final pending = pendingQuestion(task.id);
    if (pending != null && pending.kind != RunQuestionKind.clarification) {
      return 'Complete the pending application or approval step first.';
    }
    if (!{
          RunStatus.paused,
          RunStatus.failed,
          RunStatus.review,
          RunStatus.waitingInput,
          RunStatus.saved,
        }.contains(task.status) ||
        task.status == RunStatus.waitingInput && pending == null) {
      return 'This run is no longer stopped at a recoverable checkpoint.';
    }
    if (scopedSources(task.id).length != task.spec.sourceIds.length) {
      return 'A source in this run’s approved scope was removed.';
    }
    for (final id in task.spec.prerequisites) {
      final status = run(id)?.status;
      if (status?.hasResult != true) {
        return 'Finish the prerequisite runs before resuming this run.';
      }
    }
    return null;
  }

  void queueCheckpointReview(
    String id,
    ReviewerConfig reviewer, {
    required int extraActions,
    required bool shareWithReviewer,
    ResearchRequest? restoreWebSearch,
  }) => _atomic(() {
    final current = run(id);
    if (current == null) throw const FormatException('This run was removed.');
    final blocker = checkpointReviewBlock(current);
    if (blocker != null) throw FormatException(blocker);
    if (!reviewer.provider.local && !shareWithReviewer) {
      throw const FormatException(
        'Approve sharing this checkpoint with the remote reviewer first.',
      );
    }
    if (extraActions < 0 || extraActions > 32) {
      throw const FormatException('Add up to 32 actions to the checkpoint.');
    }
    final limit = current.spec.stepLimit + extraActions;
    if (limit <= current.step) {
      throw const FormatException('Add actions to continue this checkpoint.');
    }
    final previous = events(id).lastOrNull;
    final recovery = CheckpointReview(
      attempt: (current.spec.checkpointReview?.attempt ?? 0) + 1,
      step: current.step,
      actionLimit: limit,
      status: current.status,
      reason: clip(
        redact(
          [
            if (previous != null) previous.title,
            if (current.summary.isNotEmpty)
              current.summary
            else if (previous != null && previous.detail.isNotEmpty)
              previous.detail,
          ].join('\n'),
        ),
        2600,
      ),
    );
    final spec = current.spec.toJson()
      ..['reviewer'] = reviewer.toJson()
      ..['checkpointReview'] = recovery.toJson();
    if (restoreWebSearch != null) {
      spec.remove('webDisabled');
      spec['searchScope'] = restoreWebSearch.toJson();
      _event(id, 'state', 'Web research resumed', restoreWebSearch.input);
    }
    if (!reviewer.provider.local) spec['share'] = true;
    _db.execute('UPDATE runs SET spec = ? WHERE id = ?', [
      jsonEncode(spec),
      id,
    ]);
    _setStatus(id, RunStatus.queued, '');
    final model = reviewer.provider.model.isEmpty
        ? 'Automatic model selection'
        : reviewer.provider.model;
    _event(
      id,
      'reviewer',
      'Checkpoint review queued',
      'Step ${current.step} · $model · ${limit - current.step} actions available',
    );
  });

  RunRecord prepareCheckpointSearch(
    RunRecord current,
    ResearchRequest scope, {
    bool deferLookup = false,
  }) {
    final spec = current.spec.toJson()..['searchScope'] = scope.toJson();
    if (deferLookup) spec.remove('research');
    _saveRunSpec(current.id, spec);
    return run(current.id)!;
  }

  bool dismissCheckpointQuestion(String id, String questionId) => _atomic(() {
    final question = pendingQuestion(id);
    if (run(id)?.status != RunStatus.running ||
        question?.id != questionId ||
        question?.kind != RunQuestionKind.clarification) {
      return false;
    }
    _db.execute(
      "UPDATE run_questions SET answer = '' WHERE run_id = ? AND id = ? AND answer IS NULL",
      [id, questionId],
    );
    _event(
      id,
      'reviewer',
      'Continuing without the optional reply',
      question!.prompt,
    );
    return true;
  });

  bool blockUnavailablePrerequisites() {
    final blocked = _db.select(r'''
      SELECT task.id FROM runs task
      WHERE task.status = 'queued' AND EXISTS (
        SELECT 1 FROM json_each(json_extract(task.spec, '$.prerequisites')) needs
        LEFT JOIN runs prerequisite ON prerequisite.id = needs.value
        WHERE prerequisite.id IS NULL OR prerequisite.status IN ('failed', 'cancelled', 'review')
      )
    ''');
    if (blocked.isEmpty) return false;
    _atomic(() {
      for (final row in blocked) {
        final id = row['id'] as String;
        const detail =
            'A prerequisite failed, was cancelled, was removed, or needs review. Choose Reuse objective to select another prerequisite.';
        _setStatus(id, RunStatus.review, detail);
        _event(id, 'state', 'Prerequisite unavailable', detail);
      }
    });
    return true;
  }

  RunRecord? run(String id) {
    final rows = _db.select('SELECT * FROM runs WHERE id = ?', [id]);
    return rows.isEmpty ? null : RunRecord(rows.first);
  }

  RunRecord updateTaskRouting(
    RunRecord run, {
    ResearchRequest? research,
    required OutputKind output,
    required bool visible,
  }) => _atomic(() {
    final spec = run.spec.toJson()..['output'] = output.name;
    if (research != null) spec['research'] = research.toJson();
    if (visible) spec['visibleResearch'] = true;
    _saveRunSpec(run.id, spec);
    _event(
      run.id,
      'state',
      'Task tools configured',
      [
        if (research != null) research.kind.label,
        if (output != run.spec.output) output.label,
      ].join(' · '),
    );
    return this.run(run.id)!;
  });

  RunRecord recordDefaultResearchFailure(RunRecord run, String detail) =>
      _atomic(() {
        final spec = run.spec.toJson()..remove('research');
        _saveRunSpec(run.id, spec);
        _event(run.id, 'state', 'Default web research unavailable', detail);
        return this.run(run.id)!;
      });

  List<RunQuestion> questions(String id) => _db
      .select('SELECT * FROM run_questions WHERE run_id = ? ORDER BY rowid', [
        id,
      ])
      .map(RunQuestion.new)
      .toList();

  RunQuestion? pendingQuestion(String id) => _db
      .select(
        'SELECT * FROM run_questions WHERE run_id = ? AND answer IS NULL',
        [id],
      )
      .map(RunQuestion.new)
      .firstOrNull;

  void ask(
    String id,
    String prompt, {
    RunQuestionKind kind = RunQuestionKind.clarification,
    List<String> choices = const [],
    String? target,
    bool reopen = false,
  }) => _atomic(() {
    final task = run(id);
    final eligible =
        task != null &&
        (task.status == RunStatus.running ||
            (reopen &&
                task.status == RunStatus.answered &&
                task.step < task.spec.stepLimit &&
                artifact(id) == null &&
                scopedSources(id).length == task.spec.sourceIds.length));
    if (!eligible || pendingQuestion(id) != null) {
      throw const FormatException('This run cannot open another question.');
    }
    final question = redact(
      requiredText(
        {'question': prompt},
        'question',
        max: 1500,
        multiline: true,
      ),
    );
    final safeChoices = stringList(choices, limit: 6).map(redact).toList();
    final previous = questions(id);
    if (kind == RunQuestionKind.clarification &&
        (previous.length >= 8 ||
            !reopen &&
                previous.any(
                  (item) => item.prompt.toLowerCase() == question.toLowerCase(),
                ))) {
      throw const FormatException(
        'Use the answers already given or ask a different, necessary question.',
      );
    }
    _db.execute(
      'INSERT INTO run_questions (id, run_id, kind, prompt, choices, target) VALUES (?, ?, ?, ?, ?, ?)',
      [makeId(), id, kind.name, question, jsonEncode(safeChoices), target],
    );
    _setStatus(id, RunStatus.waitingInput, '');
    _event(
      id,
      'state',
      kind == RunQuestionKind.jobBrowser
          ? 'Application browser requested'
          : 'Asked for input',
      question,
    );
  });

  RunQuestion requireQuestion(String runId, String questionId) {
    final question = pendingQuestion(runId);
    if (run(runId)?.status != RunStatus.waitingInput ||
        question == null ||
        question.id != questionId) {
      throw const FormatException(
        'This question has already been answered or closed.',
      );
    }
    return question;
  }

  void answerQuestion(String runId, String questionId, String answer) =>
      _atomic(() {
        final question = requireQuestion(runId, questionId);
        if (question.kind == RunQuestionKind.jobForm ||
            question.kind == RunQuestionKind.jobBrowser) {
          throw const FormatException(
            'Open the application in Web forms to continue.',
          );
        }
        final reply = redact(
          requiredText({'reply': answer}, 'reply', max: 3000, multiline: true),
        );
        _db.execute('UPDATE run_questions SET answer = ? WHERE id = ?', [
          reply,
          questionId,
        ]);
        _setStatus(runId, RunStatus.queued, '');
        _event(runId, 'state', 'Reply received', 'Run queued with your reply.');
      });

  void confirmJobForm(String runId, String questionId) => _atomic(() {
    final question = requireQuestion(runId, questionId);
    if (question.kind != RunQuestionKind.jobBrowser) {
      throw const FormatException(
        'This run has no application awaiting confirmation.',
      );
    }
    const message = 'You confirmed the application was submitted.';
    _db.execute('UPDATE run_questions SET answer = ? WHERE id = ?', [
      message,
      questionId,
    ]);
    _setStatus(runId, RunStatus.answered, message);
    _event(runId, 'state', 'Application confirmed', message);
  });

  void recheckJobLink(String id, String questionId) => _atomic(() {
    final question = requireQuestion(id, questionId);
    if (question.kind != RunQuestionKind.jobForm) {
      throw const FormatException('This link has already been checked.');
    }
    _db.execute('UPDATE run_questions SET answer = ? WHERE id = ?', [
      'Application link check requested.',
      questionId,
    ]);
    _setStatus(id, RunStatus.queued, '');
    _event(id, 'state', 'Application link queued for checking', '');
  });

  void replaceJobLink(String id, String questionId) => _atomic(() {
    final question = requireQuestion(id, questionId);
    if (question.kind != RunQuestionKind.jobBrowser) {
      throw const FormatException(
        'There is no application browser link to replace.',
      );
    }
    _db.execute('UPDATE run_questions SET answer = ? WHERE id = ?', [
      'A different application link was requested.',
      questionId,
    ]);
    const prompt =
        'Choose another posting or paste its direct HTTPS application link.';
    _db.execute(
      'INSERT INTO run_questions (id, run_id, kind, prompt, choices) VALUES (?, ?, ?, ?, ?)',
      [makeId(), id, RunQuestionKind.jobLink.name, prompt, '[]'],
    );
    _event(id, 'state', 'Application link replacement requested', prompt);
  });

  List<RunEvent> events(String id) => _db
      .select('SELECT * FROM events WHERE run_id = ? ORDER BY seq', [id])
      .map(RunEvent.new)
      .toList();

  List<Json> observations(String id) => _db
      .select(
        'SELECT result FROM observations WHERE run_id = ? ORDER BY step',
        [id],
      )
      .map((row) => object(jsonDecode(row['result'] as String)))
      .toList();

  String? previousAnswer(String id) =>
      _db.select(
            "SELECT detail FROM events WHERE run_id = ? AND kind = 'state' "
            "AND title IN ('Answer provided', 'Run completed') ORDER BY seq DESC LIMIT 1",
            [id],
          ).firstOrNull?['detail']
          as String?;

  Json? observationAt(String id, int step) {
    final row = _db.select(
      'SELECT result FROM observations WHERE run_id = ? AND step = ?',
      [id, step],
    ).firstOrNull;
    return row == null ? null : object(jsonDecode(row['result'] as String));
  }

  Json? reviewerResult(String id, String key) {
    final row = _db.select(
      'SELECT result FROM run_reviews WHERE run_id = ? AND review_key = ?',
      [id, key],
    ).firstOrNull;
    return row == null ? null : object(jsonDecode(row['result'] as String));
  }

  List<Json> reviewerResults(
    String id, {
    String? phase,
    String? keyPrefix,
  }) => _db
      .select(
        'SELECT result FROM run_reviews WHERE run_id = ? AND (? IS NULL OR phase = ?) AND (? IS NULL OR review_key LIKE ?) ORDER BY rowid',
        [id, phase, phase, keyPrefix, keyPrefix == null ? null : '$keyPrefix%'],
      )
      .map((row) => object(jsonDecode(row['result'] as String)))
      .toList();

  void recordReviewerResult(
    String id,
    String key,
    String phase,
    Json result,
    String title,
    String detail,
  ) => _atomic(() {
    _db.execute(
      'INSERT OR IGNORE INTO run_reviews (run_id, review_key, phase, result) VALUES (?, ?, ?, ?)',
      [id, key, phase, jsonEncode(result)],
    );
    if (_db.updatedRows != 0) _event(id, 'reviewer', title, detail);
  });

  List<Json> unavailablePages(String id) => _db
      .select(
        'SELECT url, status, reason FROM unavailable_pages WHERE run_id = ? ORDER BY rowid',
        [id],
      )
      .map(Json.of)
      .toList();

  void recordUnavailablePage(
    String id,
    Uri address,
    String reason,
    int? status,
  ) => _atomic(() {
    _db.execute(
      'INSERT OR IGNORE INTO unavailable_pages (run_id, url, status, reason) VALUES (?, ?, ?, ?)',
      [id, address.toString(), status, reason],
    );
    if (_db.updatedRows > 0) {
      _event(
        id,
        'browser',
        'Publisher page unavailable',
        '$address\n\n$reason',
      );
    }
  });

  int seen(String id, String fingerprint) =>
      _db.select(
            'SELECT count(*) AS total FROM observations WHERE run_id = ? AND fingerprint = ?',
            [id, fingerprint],
          ).first['total']
          as int;

  Set<String> evidence(String id) => _db
      .select('SELECT source_id FROM evidence WHERE run_id = ?', [id])
      .map((row) => row['source_id'] as String)
      .toSet();

  Artifact? artifact(String id) {
    final rows = _db.select('SELECT * FROM artifacts WHERE run_id = ?', [id]);
    return rows.isEmpty ? null : Artifact(rows.first);
  }

  void transition(
    String id,
    RunStatus status,
    String title, [
    String detail = '',
  ]) => _atomic(() {
    _setStatus(id, status, detail);
    _event(id, 'state', title, detail);
  });

  void _setStatus(String id, RunStatus status, String summary) => _db.execute(
    'UPDATE runs SET status = ?, summary = ? WHERE id = ?',
    [status.name, redact(summary), id],
  );

  void complete(
    String id,
    String message,
    String evidence, {
    Artifact? artifact,
    bool reviewUnavailable = false,
  }) => _atomic(() {
    if (artifact != null) {
      _saveArtifact(id, artifact);
      _event(id, 'tool', 'Saved deliverable', artifact.title);
    }
    _event(id, 'verify', 'Evidence checks passed', evidence);
    _setStatus(
      id,
      reviewUnavailable ? RunStatus.saved : RunStatus.completed,
      message,
    );
    _event(
      id,
      'state',
      reviewUnavailable
          ? 'Report saved with review unavailable'
          : 'Run completed',
      message,
    );
  });

  void model(String id, String model) => _atomic(() {
    _db.execute('UPDATE runs SET model = ? WHERE id = ?', [model, id]);
    _event(id, 'model', 'Model selected', model);
  });

  void event(String id, String kind, String title, String detail) =>
      _event(id, kind, title, detail);

  void _event(
    String id,
    String kind,
    String title,
    String detail,
  ) => _db.execute(
    'INSERT INTO events(run_id, kind, title, detail, created) VALUES (?, ?, ?, ?, ?)',
    [
      id,
      kind,
      redact(title),
      redact(
        kind == 'state' &&
                (title == 'Answer provided' || title == 'Run completed')
            ? detail
            : clip(detail, switch (kind) {
                'state' || 'browser' || 'finding' => 4500,
                'direction' || 'direction_write' => 1800,
                _ => 650,
              }),
      ),
      _now,
    ],
  );

  void checkpoint({
    required String id,
    required int step,
    required String fingerprint,
    required String title,
    required String detail,
    required Json result,
    String? sourceId,
    Artifact? artifact,
    String? finding,
    bool rejected = false,
  }) => _atomic(() {
    _db.execute('UPDATE runs SET step = ? WHERE id = ?', [step, id]);
    _db.execute('INSERT INTO observations VALUES (?, ?, ?, ?)', [
      id,
      step,
      fingerprint,
      jsonEncode(result),
    ]);
    if (sourceId != null) {
      _db.execute('INSERT OR IGNORE INTO evidence VALUES (?, ?)', [
        id,
        sourceId,
      ]);
    }
    if (artifact != null) _saveArtifact(id, artifact);
    _event(id, rejected ? 'error' : 'tool', title, detail);
    if (finding != null) _event(id, 'finding', 'Findings recorded', finding);
  });

  void _saveArtifact(String id, Artifact artifact) =>
      _db.execute('INSERT OR REPLACE INTO artifacts VALUES (?, ?, ?, ?, ?)', [
        id,
        artifact.title,
        artifact.body,
        artifact.kind.name,
        jsonEncode(artifact.evidence),
      ]);

  void deleteRun(String id) => _db.execute(
    "DELETE FROM runs WHERE id = ? AND status NOT IN ('running', 'queued')",
    [id],
  );

  List<Workflow> workflows() => _db
      .select('SELECT * FROM workflows ORDER BY due IS NULL, due, name')
      .map(Workflow.new)
      .toList();

  String saveWorkflow(String name, RunSpec spec, {String? id}) => _atomic(() {
    final checkedName = redact(requiredText({'name': name}, 'name', max: 100));
    validateWorkflowInputs(spec.objective);
    final identifier = id ?? makeId();
    final serialized = jsonEncode(spec.toJson());
    final current = _db.select(
      'SELECT name, spec FROM workflows WHERE id = ?',
      [identifier],
    ).firstOrNull;
    if (current?['name'] == checkedName && current?['spec'] == serialized) {
      return identifier;
    }
    _db.execute(
      '''
      INSERT INTO workflows(id, name, spec) VALUES (?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET name = excluded.name, spec = excluded.spec,
        due = NULL, interval_minutes = 0
    ''',
      [identifier, checkedName, serialized],
    );
    _db.execute(
      '''
      INSERT INTO workflow_revisions (workflow_id, revision, name, spec, created)
      VALUES (?, (SELECT COALESCE(MAX(revision), 0) + 1 FROM workflow_revisions WHERE workflow_id = ?), ?, ?, ?)
    ''',
      [identifier, identifier, checkedName, serialized, _now],
    );
    return identifier;
  });

  List<WorkflowRevision> workflowHistory(String id) => _db
      .select(
        '''
    SELECT revision, name, spec, created FROM workflow_revisions
    WHERE workflow_id = ? ORDER BY revision DESC
  ''',
        [id],
      )
      .map(WorkflowRevision.new)
      .toList();

  void setSchedule(Workflow workflow, DateTime? due, int interval) {
    if (due != null && workflowInputs(workflow.spec.objective).isNotEmpty) {
      throw const FormatException(
        'Run this workflow interactively to supply its inputs.',
      );
    }
    if (due != null &&
        (!workflow.spec.provider.local ||
            workflow.spec.reviewer?.provider.local == false ||
            interval < 0 ||
            (interval > 0 && interval < 15))) {
      throw const FormatException(
        'Schedules require local providers and intervals of at least 15 minutes.',
      );
    }
    _db.execute(
      'UPDATE workflows SET due = ?, interval_minutes = ? WHERE id = ?',
      [due?.millisecondsSinceEpoch, due == null ? 0 : interval, workflow.id],
    );
  }

  void deleteWorkflow(String id) =>
      _db.execute('DELETE FROM workflows WHERE id = ?', [id]);

  bool dispatchDue(void Function(Workflow, String) onRejected) {
    final now = _now;
    final due = _db
        .select('SELECT * FROM workflows WHERE due <= ? ORDER BY due LIMIT 4', [
          now,
        ])
        .map(Workflow.new)
        .toList();
    for (final workflow in due) {
      _atomic(() {
        try {
          if (!workflow.spec.provider.local ||
              workflow.spec.reviewer?.provider.local == false) {
            throw const FormatException(
              'Scheduled workflows require local worker and reviewer providers.',
            );
          }
          if (workflowInputs(workflow.spec.objective).isNotEmpty) {
            throw const FormatException(
              'This workflow needs input values. Run it interactively.',
            );
          }
          _enqueue(
            configureNewRunResearch(workflow.spec, windows: Platform.isWindows),
            workflow: workflow.name,
          );
          final interval = workflow.everyMinutes * 60000;
          final previous = workflow.due!.millisecondsSinceEpoch;
          final next = interval == 0
              ? null
              : previous + ((now - previous) ~/ interval + 1) * interval;
          _db.execute('UPDATE workflows SET due = ? WHERE id = ?', [
            next,
            workflow.id,
          ]);
        } on FormatException catch (error) {
          _db.execute(
            'UPDATE workflows SET due = NULL, interval_minutes = 0 WHERE id = ?',
            [workflow.id],
          );
          onRejected(workflow, error.message);
        }
      });
    }
    return due.isNotEmpty;
  }
}
