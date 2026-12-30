import 'dart:convert';
import 'dart:math';

typedef Json = Map<String, Object?>;

const maxRunSources = 12;
const maxRunSourcesWithDesktopEvidence = maxRunSources + 2;
const maxDetailedAnswerChars = 12000;
const maxMemoryTitleChars = 120;
const maxMemoryContentChars = 180000;

Json object(Object? value) {
  if (value is Map<String, Object?>) return value;
  throw const FormatException('Expected a JSON object.');
}

String requiredText(
  Json data,
  String key, {
  required int max,
  bool multiline = false,
}) {
  final value = data[key];
  if (value is! String || value.trim().isEmpty || value.length > max) {
    throw FormatException('$key must contain 1 to $max characters.');
  }
  final controls = multiline
      ? RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]')
      : RegExp(r'[\x00-\x1f]');
  if (controls.hasMatch(value)) {
    throw FormatException('$key contains unsupported control characters.');
  }
  return value.trim();
}

void onlyKeys(Json data, Set<String> allowed) {
  if (data.keys.any((key) => !allowed.contains(key))) {
    throw const FormatException('Unexpected fields.');
  }
}

List<String> stringList(Object? value, {int limit = 12}) {
  if (value is! List ||
      value.length > limit ||
      value.any((item) => item is! String || item.length > 120)) {
    throw const FormatException('Expected a bounded list of strings.');
  }
  return value.cast<String>();
}

String makeId() {
  final random = Random.secure();
  return List.generate(
    12,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String clip(String text, int length) {
  if (text.length <= length) return text;
  final end = text.codeUnitAt(length - 1);
  return text.substring(
    0,
    end >= 0xd800 && end <= 0xdbff ? length - 1 : length,
  );
}

String redact(String value) => value
    .replaceAll(
      RegExp(
        r'\b(?:sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9_]{15,}|github_pat_[A-Za-z0-9_]{15,}|AIza[A-Za-z0-9_-]{25,})\b',
      ),
      '[redacted]',
    )
    .replaceAllMapped(
      RegExp(
        r'''((?:api[_ -]?key|access[_ -]?token|password|client[_ -]?secret)\s*["']?\s*[:=]\s*["']?)[^\s"',;]{4,}''',
        caseSensitive: false,
      ),
      (match) => '${match[1]}[redacted]',
    )
    .replaceAll(
      RegExp(r'\bBearer\s+[A-Za-z0-9._~+/-]{8,}={0,2}', caseSensitive: false),
      'Bearer [redacted]',
    )
    .replaceAll(
      RegExp(
        r'-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----',
      ),
      '[redacted private key]',
    );

enum OutputKind {
  answer('Answer', ''),
  markdown('Markdown report', 'md'),
  csv('CSV table', 'csv');

  const OutputKind(this.label, this.extension);
  final String label;
  final String extension;
}

enum RunStatus {
  queued('Queued'),
  running('Running'),
  paused('Paused'),
  waitingInput('Waiting for you'),
  completed('Verified'),
  saved('Saved · review unavailable'),
  answered('Answered'),
  review('Needs review'),
  failed('Failed'),
  cancelled('Cancelled');

  const RunStatus(this.label);
  final String label;
  bool get hasFinalArtifact => this == completed || this == saved;
  bool get hasResult => hasFinalArtifact || this == answered;
  bool get terminal =>
      hasResult || const {review, failed, cancelled}.contains(this);
}

enum ProviderKind {
  ollama('Ollama', 'http://127.0.0.1:11434'),
  compatible('OpenAI-compatible', 'http://127.0.0.1:1234/v1'),
  anthropic('Anthropic', 'https://api.anthropic.com/v1', 'ANTHROPIC_API_KEY'),
  gemini(
    'Gemini',
    'https://generativelanguage.googleapis.com/v1beta',
    'GEMINI_API_KEY',
  );

  const ProviderKind(this.label, this.defaultEndpoint, [this.keyVariable]);
  final String label;
  final String defaultEndpoint;
  final String? keyVariable;
}

enum Profile {
  balanced('Balanced'),
  lightweight('Lightweight'),
  deep('Deep');

  const Profile(this.label);
  final String label;
}

class ProviderConfig {
  const ProviderConfig({
    this.kind = ProviderKind.ollama,
    this.endpoint = 'http://127.0.0.1:11434',
    this.model = '',
    this.profile = Profile.balanced,
    this.useApiKey = false,
    this.contextTokens,
    this.modelContextTokens = const {},
  });

  factory ProviderConfig.fromJson(Json data) => ProviderConfig(
    kind: ProviderKind.values.byName(data['kind'] as String),
    endpoint: data['endpoint'] as String,
    model: data['model'] as String,
    profile: Profile.values.byName(data['profile'] as String),
    useApiKey: data['useApiKey'] == true,
    contextTokens: data['contextTokens'] as int?,
    modelContextTokens: Map.unmodifiable(
      object(
        data['modelContextTokens'] ?? const <String, Object?>{},
      ).cast<String, int>(),
    ),
  );

  final ProviderKind kind;
  final String endpoint;
  final String model;
  final Profile profile;
  final bool useApiKey;
  final int? contextTokens;
  final Map<String, int> modelContextTokens;

  ProviderConfig withModel(String model) => ProviderConfig(
    kind: kind,
    endpoint: endpoint,
    model: model,
    profile: profile,
    useApiKey: useApiKey,
    contextTokens: contextTokens,
    modelContextTokens: modelContextTokens,
  );

  int requestedContextFor(String modelId) =>
      modelContextTokens[modelId] ?? contextTokens ?? defaultContextTokens;

  int get defaultContextTokens => switch (profile) {
    Profile.lightweight => 8192,
    Profile.balanced => 12288,
    Profile.deep => 16384,
  };

  Uri get base {
    final address = Uri.tryParse(endpoint.trim());
    if (address == null ||
        !address.hasAuthority ||
        address.host.isEmpty ||
        address.userInfo.isNotEmpty ||
        address.hasQuery ||
        address.hasFragment ||
        !{'http', 'https'}.contains(address.scheme)) {
      throw const FormatException(
        'Enter an HTTP or HTTPS API base URL without credentials or query parameters.',
      );
    }
    final normalized = address.host == 'localhost'
        ? address.replace(host: '127.0.0.1')
        : address;
    final local = isLoopbackHost(normalized.host);
    if ((!local && normalized.scheme != 'https') ||
        (kind == ProviderKind.ollama && !local) ||
        (useApiKey && kind != ProviderKind.compatible)) {
      throw const FormatException(
        'Ollama must use a loopback address. Remote compatible providers require HTTPS.',
      );
    }
    final base = normalized.replace(
      path: normalized.path.replaceFirst(RegExp(r'/+$'), ''),
    );
    if (kind.keyVariable != null && base != Uri.parse(kind.defaultEndpoint)) {
      throw FormatException('${kind.label} uses its official API endpoint.');
    }
    return base;
  }

  bool get local => isLoopbackHost(base.host);

  Json toJson() {
    if (contextTokens case final tokens? when tokens < 1) {
      throw const FormatException('Enter a positive context length in tokens.');
    }
    if (modelContextTokens.entries.any(
      (entry) => entry.key.trim().isEmpty || entry.value < 1,
    )) {
      throw const FormatException(
        'Model context overrides require a model and a positive length.',
      );
    }
    return {
      'kind': kind.name,
      'endpoint': base.toString(),
      'model': model.trim(),
      'profile': profile.name,
      'useApiKey': useApiKey,
      if (kind == ProviderKind.ollama && contextTokens != null)
        'contextTokens': contextTokens,
      if (kind == ProviderKind.ollama && modelContextTokens.isNotEmpty)
        'modelContextTokens': modelContextTokens,
    };
  }
}

bool isLoopbackHost(String host) => host == '127.0.0.1' || host == '::1';

class ReviewerConfig {
  const ReviewerConfig({
    this.provider = const ProviderConfig(profile: Profile.lightweight),
    this.revisions = 3,
    this.minutes = 30,
  });

  factory ReviewerConfig.fromJson(Json data) => ReviewerConfig(
    provider: ProviderConfig.fromJson(object(data['provider'])),
    revisions: data['revisions'] as int? ?? 3,
    minutes: data['minutes'] as int? ?? 30,
  );

  final ProviderConfig provider;
  final int revisions;
  final int minutes;

  Json toJson() {
    if (revisions < 1 ||
        revisions > 5 ||
        !{15, 30, 60, 120}.contains(minutes)) {
      throw const FormatException(
        'Choose a supported review limit and run duration.',
      );
    }
    if (provider.kind != ProviderKind.ollama && provider.model.trim().isEmpty) {
      throw const FormatException('Choose a reviewer chat model.');
    }
    return {
      'provider': provider.toJson(),
      'revisions': revisions,
      'minutes': minutes,
    };
  }
}

enum ResearchKind {
  web('Web search'),
  news('Recent news'),
  page('Public page'),
  browser('Browser session');

  const ResearchKind(this.label);
  final String label;
}

enum WebBrowser {
  system('default browser'),
  chrome('Google Chrome'),
  edge('Microsoft Edge');

  const WebBrowser(this.label);
  final String label;
}

enum WindowsApp {
  calculator('Calculator'),
  notepad('Notepad'),
  paint('Paint'),
  explorer('File Explorer'),
  browser('Browser');

  const WindowsApp(this.label);
  final String label;
}

class ResearchRequest {
  const ResearchRequest(this.kind, this.input, {this.followPages = false});

  factory ResearchRequest.fromJson(Json data) => ResearchRequest(
    ResearchKind.values.byName(data['kind'] as String),
    data['input'] as String,
    followPages: data['followPages'] == true,
  );

  final ResearchKind kind;
  final String input;
  final bool followPages;

  Json toJson() => {
    'kind': kind.name,
    'input': input,
    if (followPages) 'followPages': true,
  };
}

class InstalledApp {
  const InstalledApp(this.id, this.label);

  factory InstalledApp.fromJson(Json data) =>
      InstalledApp(data['id'] as String, data['label'] as String);

  final String id;
  final String label;

  Json toJson() => {'id': id, 'label': label};
}

enum RunPriority {
  low('Low'),
  normal('Normal'),
  high('High');

  const RunPriority(this.label);
  final String label;
}

class CheckpointReview {
  const CheckpointReview({
    required this.attempt,
    required this.step,
    required this.actionLimit,
    required this.status,
    required this.reason,
  });

  factory CheckpointReview.fromJson(Json data) => CheckpointReview(
    attempt: data['attempt'] as int,
    step: data['step'] as int,
    actionLimit: data['actionLimit'] as int,
    status: RunStatus.values.byName(data['status'] as String),
    reason: data['reason'] as String,
  );

  final int attempt, step, actionLimit;
  final RunStatus status;
  final String reason;
  String get keyPrefix => 'checkpoint/$attempt/';

  Json toJson() => {
    'attempt': attempt,
    'step': step,
    'actionLimit': actionLimit,
    'status': status.name,
    'reason': reason,
  };
}

class RunSpec {
  const RunSpec({
    required this.objective,
    required this.sourceIds,
    required this.output,
    required this.provider,
    this.canWrite = true,
    this.share = false,
    this.maxSteps = 12,
    this.research,
    this.defaultResearch = false,
    this.searchScope,
    this.researchLinks = const [],
    this.calculator = false,
    this.notepad = false,
    this.paint = false,
    this.explorer = false,
    this.browserOrigin,
    this.visibleResearch = false,
    this.webDisabled = false,
    this.inferOutput = true,
    this.launchApp,
    this.installedApp,
    this.priority = RunPriority.normal,
    this.team = false,
    this.reviewer,
    this.reviewerRevision = 0,
    this.checkpointReview,
    this.conclusionLimit,
    this.directionLimit,
    this.evidenceParent,
    this.prerequisites = const [],
    this.includePrerequisiteOutputs = false,
    this.prerequisiteOutputIds = const [],
    this.toolPluginIds = const [],
  });

  factory RunSpec.fromJson(Json data) => RunSpec(
    objective: data['objective'] as String,
    sourceIds: stringList(
      data['sourceIds'],
      limit: maxRunSourcesWithDesktopEvidence,
    ),
    output: OutputKind.values.byName(data['output'] as String),
    provider: ProviderConfig.fromJson(object(data['provider'])),
    canWrite: data['canWrite'] == true,
    share: data['share'] == true,
    maxSteps: data['maxSteps'] as int,
    research: data['research'] == null
        ? null
        : ResearchRequest.fromJson(object(data['research'])),
    defaultResearch: data['defaultResearch'] == true,
    searchScope: data['searchScope'] == null
        ? null
        : ResearchRequest.fromJson(object(data['searchScope'])),
    researchLinks: (data['researchLinks'] as List?)?.cast<String>() ?? const [],
    calculator: data['calculator'] == true,
    notepad: data['notepad'] == true,
    paint: data['paint'] == true,
    explorer: data['explorer'] == true,
    browserOrigin: data['browserOrigin'] as String?,
    visibleResearch: data['visibleResearch'] == true,
    webDisabled: data['webDisabled'] == true,
    inferOutput: data['inferOutput'] != false,
    launchApp: data['launchApp'] is String
        ? WindowsApp.values.byName(data['launchApp'] as String)
        : null,
    installedApp: data['installedApp'] == null
        ? null
        : InstalledApp.fromJson(object(data['installedApp'])),
    priority: RunPriority.values.firstWhere(
      (priority) => priority.name == data['priority'],
      orElse: () => RunPriority.normal,
    ),
    team: data['team'] == true,
    reviewer: data['reviewer'] == null
        ? null
        : ReviewerConfig.fromJson(object(data['reviewer'])),
    reviewerRevision: data['reviewerRevision'] as int? ?? 0,
    checkpointReview: data['checkpointReview'] == null
        ? null
        : CheckpointReview.fromJson(object(data['checkpointReview'])),
    conclusionLimit: data['conclusionLimit'] as int?,
    directionLimit: data['directionLimit'] as int?,
    evidenceParent: data['evidenceParent'] as String?,
    prerequisites: stringList(data['prerequisites'] ?? const [], limit: 8),
    includePrerequisiteOutputs: data['includePrerequisiteOutputs'] == true,
    prerequisiteOutputIds: stringList(
      data['prerequisiteOutputIds'] ?? const [],
      limit: 8,
    ),
    toolPluginIds: stringList(data['toolPluginIds'] ?? const [], limit: 3),
  );

  final String objective;
  final List<String> sourceIds;
  final OutputKind output;
  final ProviderConfig provider;
  final bool canWrite;
  final bool share;
  final int maxSteps;
  final ResearchRequest? research;
  final bool defaultResearch;
  final ResearchRequest? searchScope;
  final List<String> researchLinks;
  final bool calculator;
  final bool notepad;
  final bool paint;
  final bool explorer;
  final String? browserOrigin;
  final bool visibleResearch;
  final bool webDisabled;
  final bool inferOutput;
  final WindowsApp? launchApp;
  final InstalledApp? installedApp;
  final RunPriority priority;
  final bool team;
  final ReviewerConfig? reviewer;
  final int reviewerRevision;
  final CheckpointReview? checkpointReview;
  String? get reviewerKeyPrefix => reviewerRevision == 0
      ? checkpointReview?.keyPrefix
      : '${checkpointReview?.keyPrefix ?? ''}reviewer/$reviewerRevision/';
  final int? conclusionLimit;
  final int? directionLimit;
  final String? evidenceParent;
  bool get concluding => conclusionLimit != null;
  bool get canExtendWebResearch =>
      !webDisabled && !concluding && searchScope?.kind == ResearchKind.web;
  int get stepLimit => max(
    max(checkpointReview?.actionLimit ?? maxSteps, conclusionLimit ?? 0),
    directionLimit ?? 0,
  );
  final List<String> prerequisites;
  final bool includePrerequisiteOutputs;
  final List<String> prerequisiteOutputIds;
  final List<String> toolPluginIds;

  Json toJson() => {
    'objective': redact(
      requiredText(
        {'objective': objective},
        'objective',
        max: 3000,
        multiline: true,
      ),
    ),
    'sourceIds': sourceIds,
    'output': output.name,
    'provider': provider.toJson(),
    'canWrite': canWrite,
    'share': share,
    'maxSteps': maxSteps,
    if (research != null) 'research': research!.toJson(),
    if (defaultResearch) 'defaultResearch': true,
    if (searchScope != null) 'searchScope': searchScope!.toJson(),
    if (researchLinks.isNotEmpty) 'researchLinks': researchLinks,
    if (calculator) 'calculator': true,
    if (notepad) 'notepad': true,
    if (paint) 'paint': true,
    if (explorer) 'explorer': true,
    if (browserOrigin != null) 'browserOrigin': browserOrigin,
    if (visibleResearch) 'visibleResearch': true,
    if (webDisabled) 'webDisabled': true,
    if (!inferOutput) 'inferOutput': false,
    if (launchApp != null) 'launchApp': launchApp!.name,
    if (installedApp != null) 'installedApp': installedApp!.toJson(),
    if (priority != RunPriority.normal) 'priority': priority.name,
    if (team) 'team': true,
    if (reviewer != null) 'reviewer': reviewer!.toJson(),
    if (reviewerRevision != 0) 'reviewerRevision': reviewerRevision,
    if (checkpointReview != null)
      'checkpointReview': checkpointReview!.toJson(),
    if (conclusionLimit != null) 'conclusionLimit': conclusionLimit,
    if (directionLimit != null) 'directionLimit': directionLimit,
    if (evidenceParent != null) 'evidenceParent': evidenceParent,
    if (prerequisites.isNotEmpty) 'prerequisites': prerequisites,
    if (includePrerequisiteOutputs) 'includePrerequisiteOutputs': true,
    if (prerequisiteOutputIds.isNotEmpty)
      'prerequisiteOutputIds': prerequisiteOutputIds,
    if (toolPluginIds.isNotEmpty) 'toolPluginIds': toolPluginIds,
  };
}

class RunRecord {
  RunRecord(Json row)
    : id = row['id'] as String,
      spec = RunSpec.fromJson(object(jsonDecode(row['spec'] as String))),
      status = RunStatus.values.byName(row['status'] as String),
      created = DateTime.fromMillisecondsSinceEpoch(row['created'] as int),
      step = row['step'] as int,
      summary = row['summary'] as String? ?? '',
      model = row['model'] as String? ?? '';

  final String id;
  final RunSpec spec;
  final RunStatus status;
  final DateTime created;
  final int step;
  final String summary;
  final String model;
}

enum RunQuestionKind { clarification, jobSearch, jobLink, jobForm, jobBrowser }

class RunQuestion {
  RunQuestion(Json row)
    : id = row['id'] as String,
      kind = RunQuestionKind.values.byName(row['kind'] as String),
      prompt = row['prompt'] as String,
      choices = stringList(jsonDecode(row['choices'] as String), limit: 6),
      answer = row['answer'] == '' ? null : row['answer'] as String?,
      target = row['target'] as String?;

  final String id;
  final RunQuestionKind kind;
  final String prompt;
  final List<String> choices;
  final String? answer, target;
}

class Source {
  Source(Json row)
    : id = row['id'] as String,
      title = row['title'] as String,
      origin = row['origin'] as String,
      kind = row['kind'] as String,
      created = DateTime.fromMillisecondsSinceEpoch(row['created'] as int),
      length = row['size'] as int;

  final String id;
  final String title;
  final String origin;
  final String kind;
  final DateTime created;
  final int length;
}

class RunEvent {
  RunEvent(Json row)
    : kind = row['kind'] as String,
      title = row['title'] as String,
      detail = row['detail'] as String,
      time = DateTime.fromMillisecondsSinceEpoch(row['created'] as int);

  RunEvent.live(this.title, this.detail)
    : kind = 'activity',
      time = DateTime.now();

  final String kind;
  final String title;
  final String detail;
  final DateTime time;
}

typedef RunDirection = ({int sequence, String text, bool writeReport});

class Artifact {
  const Artifact.create(this.title, this.body, this.kind, this.evidence);

  Artifact(Json row)
    : title = row['title'] as String,
      body = row['body'] as String,
      kind = OutputKind.values.byName(row['kind'] as String),
      evidence = (jsonDecode(row['evidence'] as String) as List).cast<String>();

  final String title;
  final String body;
  final OutputKind kind;
  final List<String> evidence;
}

class Workflow {
  Workflow(Json row)
    : id = row['id'] as String,
      name = row['name'] as String,
      spec = RunSpec.fromJson(object(jsonDecode(row['spec'] as String))),
      due = row['due'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(row['due'] as int),
      everyMinutes = row['interval_minutes'] as int;

  final String id;
  final String name;
  final RunSpec spec;
  final DateTime? due;
  final int everyMinutes;
}

class WorkflowRevision {
  WorkflowRevision(Json row)
    : number = row['revision'] as int,
      name = row['name'] as String,
      spec = RunSpec.fromJson(object(jsonDecode(row['spec'] as String))),
      saved = DateTime.fromMillisecondsSinceEpoch(row['created'] as int);

  final int number;
  final String name;
  final RunSpec spec;
  final DateTime saved;
}
