import 'job_pages.dart';
import 'sources.dart';
import 'store.dart';
import 'task_route.dart';
import 'types.dart';

const recordJobsAction = 'record_job_listings';
const jobBatchSize = 8;
const jobSearchFocuses = [
  'site:job-boards.greenhouse.io',
  'site:jobs.lever.co',
  'site:jobs.ashbyhq.com',
  'site:boards.greenhouse.io',
  'site:apply.workable.com',
  'site:jobs.smartrecruiters.com',
  'site:myworkdayjobs.com',
  'site:careers.smartrecruiters.com',
  'site:jobs.jobvite.com',
  'site:jobs.workable.com',
  'site:careers.icims.com',
  'site:jobs.ashbyhq.com careers',
  'direct employer postings',
  '"careers" "open positions"',
  '"job description" "apply now"',
];

const softwareJobSearchFocuses = [
  '"software engineer" careers',
  '"software developer" careers',
  '"backend engineer" careers',
  '"platform engineer" careers',
  '"distributed systems" careers',
];

String jobSearchTopic(String input) => input
    .replaceAll(
      RegExp(
        r'^\s*(?:(?:up to|at least)\s+)?[1-9]\d{0,2}\s+|'
        r'\s+(?:up to|at least|total of)\s+[1-9]\d{0,2}(?:\s+of them)?\s*$',
        caseSensitive: false,
      ),
      ' ',
    )
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

int? jobListingTarget(Store store, RunRecord run) {
  final spec = run.spec;
  final objective = spec.objective;
  if (spec.launchApp != null ||
      spec.installedApp != null ||
      spec.notepad ||
      spec.calculator ||
      spec.paint ||
      spec.explorer ||
      jobApplicationObjective(objective)) {
    return null;
  }
  final directions = store.recentRunDirections(run.id).map((item) => item.text);
  final requests = [objective, ...directions];
  final mentionsJobs = RegExp(
    r'\b(?:jobs?|job listings?|job postings?|open positions?|vacancies|'
    r'(?:backend|frontend|engineering|developer|remote) roles?)\b',
    caseSensitive: false,
  );
  final listsSites = RegExp(
    r'\b(?:websites?|sites?|boards?|platforms?)\s+(?:for|to)\b|'
    r'\b\d+\s+(?:\w+\s+){0,3}(?:websites?|job boards?|sites?|platforms?)\b',
    caseSensitive: false,
  );
  final topic = spec.searchScope?.input ?? spec.research?.input ?? '';
  final hasJobContext =
      mentionsJobs.hasMatch([...requests, topic].join(' ')) ||
      store
          .scopedSources(run.id)
          .any(
            (row) =>
                isSearchOrigin(row['origin'] as String) &&
                mentionsJobs.hasMatch(row['title'] as String),
          );
  if (!hasJobContext || listsSites.hasMatch(objective)) return null;
  for (final text in requests.reversed) {
    final match = RegExp(
      r'\b([1-9]\d{0,2})\s+(?:[\w+-]+\s+){0,6}'
      r'(?:jobs?|listings?|postings?|positions?|roles?|openings?|vacancies)\b|'
      r'\b(?:up to|at least|total(?: of)?|target(?: of)?)\s+([1-9]\d{0,2})\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (match != null) return int.parse((match[1] ?? match[2])!);
  }
  return null;
}

String? jobPostingKey(String value) {
  final url = Uri.tryParse(value);
  if (url == null ||
      url.scheme != 'https' ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty) {
    return null;
  }
  final path = url.pathSegments.where((segment) => segment.isNotEmpty).toList();
  final last = path.lastOrNull?.toLowerCase();
  if (!looksLikeJobPostingUrl(url) &&
      (path.length < 2 ||
          !path
              .take(path.length - 1)
              .any(
                (segment) => const {
                  'careers',
                  'job',
                  'jobs',
                  'position',
                  'positions',
                  'openings',
                  'vacancies',
                  'job-details',
                  'jobdetail',
                  'job-posting',
                }.contains(segment.toLowerCase()),
              ) ||
          last == null ||
          const {
            'all',
            'apply',
            'list',
            'openings',
            'search',
            'jobs',
            'positions',
            'careers',
            'index.html',
            'current-openings',
            'open-positions',
          }.contains(last))) {
    return null;
  }
  final host = url.host.replaceFirst(RegExp(r'^www\.'), '');
  final normalizedHost = host == 'boards.greenhouse.io'
      ? 'job-boards.greenhouse.io'
      : host;
  if (host == 'jobs.lever.co' && last == 'apply') path.removeLast();
  final jobId = url.queryParameters['jk'];
  return '$normalizedHost/${path.join('/')}${jobId == null ? '' : '?jk=$jobId'}';
}

List<Json> savedJobListings(Store store, String id) => [
  for (final observation in store.observations(id))
    if (observation case {
      'action': recordJobsAction,
      'untrusted_result': final Json batch,
    })
      ...(batch['listings'] as List).cast<Json>(),
];

Set<String> reviewedJobPostingKeys(Store store, String id) => {
  for (final observation in store.observations(id))
    if (observation case {
      'action': recordJobsAction,
      'untrusted_result': final Json batch,
    })
      ...(batch['reviewed'] as List).cast<String>(),
};

List<Json> jobCandidates(Store store, RunRecord run) {
  final directOnly =
      RegExp(
        r'\b(?:direct|employer|company) (?:employer |company )?(?:postings|listings|links|career pages)\b',
        caseSensitive: false,
      ).hasMatch(
        [
          run.spec.objective,
          ...store.recentRunDirections(run.id).map((item) => item.text),
        ].join(' '),
      );
  final reviewed = reviewedJobPostingKeys(store, run.id);
  final candidates = <String, Json>{};
  final observed = store.evidence(run.id);
  void add(String id, String title, String url, String excerpt) {
    final key = jobPostingKey(url);
    if (key == null || reviewed.contains(key)) return;
    if (directOnly &&
        const [
          'linkedin.com',
          'indeed.com',
          'glassdoor.com',
          'ziprecruiter.com',
          'golangprojects.com',
          'dice.com',
          'arc.dev',
        ].any(
          (host) =>
              key.startsWith('$host/') ||
              key.split('/').first.endsWith('.$host'),
        )) {
      return;
    }
    candidates.putIfAbsent(
      key,
      () => {
        'url': url,
        'source_id': id,
        'title': title,
        'excerpt': clip(excerpt, 650),
      },
    );
  }

  for (final source
      in store.scopedSources(run.id, includeArchived: true).reversed) {
    final id = source['id'] as String;
    if (!observed.contains(id)) continue;
    final text = store.sourceText(id);
    if (text == null) continue;
    final origin = source['origin'] as String;
    if (isSearchOrigin(origin)) {
      for (final block in text.split(RegExp(r'\r?\n\r?\n')).skip(1)) {
        final lines = block.split('\n');
        if (lines.length < 3) continue;
        add(
          id,
          lines[0].trim(),
          lines[2].trim(),
          lines.skip(3).join(' ').trim(),
        );
      }
    } else if (source['kind'] == 'web') {
      add(id, source['title'] as String, origin, text);
    }
  }
  for (final observation in store.observations(run.id).reversed) {
    if (observation['untrusted_result'] case {
      'id': final String id,
      'job_links': final List links,
    } when observed.contains(id)) {
      for (final link in links.cast<Json>()) {
        add(
          id,
          link['title'] as String,
          link['url'] as String,
          link['excerpt'] as String,
        );
      }
    }
  }
  return candidates.values.take(jobBatchSize).toList();
}

Json recordJobListings(Store store, RunRecord run, Json arguments, int target) {
  final candidates = {
    for (final item in jobCandidates(store, run)) item['url'] as String: item,
  };
  final rows = arguments['listings'];
  final skipped = arguments['skip_urls'] ?? const [];
  if (rows is! List ||
      skipped is! List ||
      skipped.any((url) => url is! String) ||
      rows.length > jobBatchSize ||
      skipped.length > jobBatchSize) {
    throw const FormatException(
      'Review one batch of candidate URLs at a time.',
    );
  }
  final reviewed = <String>{};
  Json? use(String url) {
    final candidate = candidates[url];
    if (candidate == null) return null;
    return reviewed.add(jobPostingKey(url)!) ? candidate : null;
  }

  final listings = <Json>[];
  final remaining = target - savedJobListings(store, run.id).length;
  for (final entry in rows) {
    if (listings.length >= remaining) break;
    final row = object(entry);
    onlyKeys(row, {'url', 'title', 'employer', 'location'});
    final url = requiredText(row, 'url', max: 2048);
    final candidate = use(url);
    if (candidate == null) continue;
    listings.add({
      'url': url,
      'title': redact(requiredText(row, 'title', max: 200)),
      'employer': redact(requiredText(row, 'employer', max: 120)),
      'location': redact(requiredText(row, 'location', max: 180)),
      'source_id': candidate['source_id'],
    });
  }
  for (final url in skipped.cast<String>()) {
    use(url);
  }
  if (reviewed.isEmpty) {
    throw const FormatException(
      'Record or skip at least one exact URL from the current candidate batch.',
    );
  }
  return {'listings': listings, 'reviewed': reviewed.toList()};
}

Artifact jobListingsReport(List<Json> jobs, int target) {
  String text(Object? value) => value.toString().replaceAllMapped(
    RegExp(r'[\\`*_\[\]<>|]'),
    (match) => '\\${match[0]}',
  );
  final body = StringBuffer(
    '${jobs.length} of $target job listings collected.\n\n',
  );
  for (final (index, job) in jobs.indexed) {
    body.writeln(
      '${index + 1}. [${text(job['title'])}](<${job['url']}>)'
      ' · ${text(job['employer'])} · ${text(job['location'])}',
    );
  }
  body.writeln(
    '\nListing details are based on saved public search results and pages.',
  );
  return Artifact.create(
    'Job listings',
    body.toString(),
    OutputKind.markdown,
    {for (final job in jobs) job['source_id'] as String}.toList(),
  );
}
