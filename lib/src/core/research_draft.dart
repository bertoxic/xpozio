import 'job_collection.dart';
import 'report_markdown.dart';
import 'sources.dart';
import 'store.dart';
import 'types.dart';

const draftUpdateAction = 'update_draft';
const draftEditAction = 'edit_draft';
const draftReadAction = 'read_draft';

bool isDraftChange(Object? action) =>
    action == draftUpdateAction || action == draftEditAction;

int countResearchItems(String body) {
  final number = RegExp(r'^(\d+(?:\.\d+)*)(?:[.)])?\s+\S');
  final headings = <String>{};
  final developed = <String>{};
  final listItems = <String>{};
  String? section;
  for (final block in parseReport('', body)) {
    if (block is ReportTable) {
      if (section != null && block.rows.length > 1) developed.add(section);
      continue;
    }
    final paragraph = block as ReportParagraph;
    if (paragraph.quote || paragraph.code) continue;
    final text = paragraph.runs.map((run) => run.text).join().trim();
    if (paragraph.heading != 0) {
      section = paragraph.heading == 1 ? null : number.firstMatch(text)?[1];
      if (section != null) headings.add(section);
    } else if (text.isNotEmpty) {
      if (section != null) developed.add(section);
      if (paragraph.indent == 1 &&
          number.hasMatch('${paragraph.marker} $text')) {
        listItems.add(text.toLowerCase());
      }
    }
  }
  return headings.isEmpty
      ? listItems.length
      : developed
            .where(
              (item) => !headings.any((other) => other.startsWith('$item.')),
            )
            .length;
}

String _literal(String value) => value.replaceAllMapped(
  RegExp(r'[\\`*_[\]<>|]'),
  (match) => '\\${match[0]}',
);

String _excerpt(String value, int length) => _literal(
  clip(redact(value).replaceAll(RegExp(r'\s+'), ' ').trim(), length),
);

String _heading(String title, String? url) {
  final label = _excerpt(title, 140);
  final address = reportLink(url);
  return address == null ? label : '[$label](<${address.toString()}>)';
}

List<Json> publisherEvidence(Store store, RunRecord run) {
  final seen = store.evidence(run.id);
  return [
    for (final row in store.scopedSources(run.id, includeArchived: true))
      if (row['kind'] == 'web' &&
          seen.contains(row['id']) &&
          reportLink(row['origin'] as String) != null)
        row,
  ];
}

String? nextResearchPage(List<Json> evidence, List<String> links) {
  if (links.isEmpty) return null;
  String publisher(Uri url) => url.host.replaceFirst(RegExp(r'^www\.'), '');
  final hosts = {
    for (final row in evidence) publisher(Uri.parse(row['origin'] as String)),
  };
  return links
          .where((url) => !hosts.contains(publisher(Uri.parse(url))))
          .firstOrNull ??
      links.first;
}

const researchCoverageSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['supported_topics', 'open_questions'],
  'properties': {
    'supported_topics': {
      'type': 'array',
      'maxItems': 32,
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['topic', 'source_ids'],
        'properties': {
          'topic': {'type': 'string', 'maxLength': 200},
          'source_ids': {
            'type': 'array',
            'minItems': 1,
            'maxItems': maxRunSourcesWithDesktopEvidence,
            'items': {'type': 'string', 'maxLength': 24},
          },
        },
      },
    },
    'open_questions': {
      'type': 'array',
      'maxItems': 32,
      'items': {'type': 'string', 'maxLength': 120},
    },
  },
};

({int topics, Set<String> sources, List<String> gaps})? researchCoverage(
  Object? value,
  Set<String> evidence,
) {
  if (value is! Json) return null;
  try {
    onlyKeys(value, {'supported_topics', 'open_questions'});
    final rows = value['supported_topics'];
    if (rows is! List || rows.length > 32) return null;
    final topics = <String>{};
    final sources = <String>{};
    for (final row in rows) {
      final item = object(row);
      onlyKeys(item, {'topic', 'source_ids'});
      final topic = requiredText(item, 'topic', max: 200);
      final ids = stringList(
        item['source_ids'],
        limit: maxRunSourcesWithDesktopEvidence,
      );
      if (ids.isEmpty || !ids.every(evidence.contains)) return null;
      topics.add(topic.toLowerCase());
      sources.addAll(ids);
    }
    final gaps = stringList(value['open_questions'], limit: 32)
        .map((text) => redact(text.trim()))
        .where((text) => text.isNotEmpty)
        .toSet()
        .toList();
    return (topics: topics.length, sources: sources, gaps: gaps);
  } on FormatException {
    return null;
  }
}

String findingMarkdown(Json source, Json observation, {bool compact = false}) {
  final title = source['title'] as String;
  final origin = source['origin'] as String;
  final text = observation['text'] as String? ?? '';
  if (isSearchOrigin(origin)) {
    final results = <String>[];
    for (final block in text.split(RegExp(r'\r?\n\r?\n'))) {
      final lines = block.trim().split('\n');
      if (lines.length < 3 || reportLink(lines[2].trim()) == null) continue;
      final snippet = lines.skip(3).join(' ').trim();
      results.add(
        '- ${_heading(lines.first.trim(), lines[2].trim())}'
        '${snippet.isEmpty ? '' : ' — ${_excerpt(snippet, compact ? 125 : 245)}'}',
      );
      if (results.length == (compact ? 2 : 5)) break;
    }
    if (results.isNotEmpty) {
      return '**Search results and snippets**\n\n${results.join('\n')}';
    }
  }
  final link = observation['url'] as String? ?? origin;
  final excerpt = _excerpt(text, compact ? 250 : 490);
  return '**${_heading(title, link)}**'
      '${excerpt.isEmpty ? '' : '\n\n> $excerpt'}';
}

Artifact? workerDraft(List<Json> history) {
  for (final entry in history.reversed) {
    if (!isDraftChange(entry['action']) ||
        entry['untrusted_result'] is! Map<String, Object?>) {
      continue;
    }
    final draft = object(entry['untrusted_result']);
    return Artifact.create(
      draft['title'] as String,
      draft['body'] as String,
      OutputKind.markdown,
      (draft['source_ids'] as List).cast<String>(),
    );
  }
  return null;
}

Artifact? latestMarkdownDraft(List<Json> history, Artifact? saved) {
  final savedAt = history.lastIndexWhere(
    (entry) => entry['action'] == 'save_report',
  );
  return workerDraft(history.sublist(savedAt + 1)) ??
      (saved?.kind == OutputKind.markdown ? saved : null);
}

bool draftInputsChanged(Store store, String id, List<Json> history) {
  final lastDraft = history.lastIndexWhere(
    (entry) => isDraftChange(entry['action']),
  );
  if (lastDraft < 0 || store.receivedInputAfterDraft(id)) return true;

  final seenExcerpts = <(String, String)>{};
  for (final (index, entry) in history.indexed) {
    if (entry['untrusted_result'] case {
      'id': final String source,
      'text': final String text,
    } when text.trim().isNotEmpty) {
      if (seenExcerpts.add((source, text)) && index > lastDraft) return true;
    }
    if (index > lastDraft &&
        const {
          'create_paint_image',
          'open_workspace_explorer',
          'consult_specialists',
        }.contains(entry['action']) &&
        entry['untrusted_result'] is Json) {
      return true;
    }
  }
  return false;
}

Artifact? workingReport(Store store, RunRecord run, {Artifact? base}) {
  if (jobListingTarget(store, run) case final target?) {
    final jobs = savedJobListings(store, run.id);
    if (jobs.isNotEmpty) return jobListingsReport(jobs, target);
  }
  final history = store.observations(run.id);
  final draft = latestMarkdownDraft(history, base ?? store.artifact(run.id));
  final seen = store.evidence(run.id);
  final scope = {
    for (final row in store.scopedSources(run.id, includeArchived: true))
      row['id'] as String: row,
  };
  final findings = <String, String>{};
  for (final entry in history.reversed) {
    if (entry['untrusted_result'] case final Json data
        when data['id'] is String && data['text'] is String) {
      final id = data['id'] as String;
      final source = scope[id];
      if (source == null ||
          !seen.contains(id) ||
          draft?.evidence.contains(id) == true) {
        continue;
      }
      findings.putIfAbsent(id, () => findingMarkdown(source, data));
      if (findings.length >= 6) break;
    }
  }
  if (findings.isEmpty) return draft;
  final title = draft?.title ?? 'Collected research notes';
  return Artifact.create(
    title,
    '${draft?.body ?? '# $title\n'}\n'
    '## ${draft == null ? 'Findings so far' : 'New findings since the draft'}\n\n'
    '${findings.values.join('\n\n')}',
    OutputKind.markdown,
    {...?draft?.evidence, ...findings.keys}.toList(),
  );
}
