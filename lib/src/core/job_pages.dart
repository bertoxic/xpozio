import 'package:html/parser.dart' as html;

import 'sources.dart';
import 'transport.dart';
import 'types.dart';
import 'web_services.dart';

enum JobPageKind {
  application,
  posting,
  signIn,
  browserCheck,
  listings,
  unrelated,
}

class JobPagePreview {
  const JobPagePreview(this.kind, this.title);

  final JobPageKind kind;
  final String title;

  bool get canOpen => switch (kind) {
    JobPageKind.application ||
    JobPageKind.posting ||
    JobPageKind.signIn ||
    JobPageKind.browserCheck => true,
    _ => false,
  };

  String get detail => switch (kind) {
    JobPageKind.application =>
      'The public page contains application fields. Xpozio will inspect the live form in the browser.',
    JobPageKind.posting =>
      'The public page is a job posting. Xpozio will look for its application in the browser.',
    JobPageKind.signIn =>
      'The application site requires sign-in. After signing in, continue in Xpozio to inspect the form.',
    JobPageKind.browserCheck =>
      'The public reader could not confirm the form. Xpozio will check the posting in the browser.',
    JobPageKind.listings =>
      'This page lists jobs. Choose one posting and paste its direct link.',
    JobPageKind.unrelated =>
      'Xpozio found no job posting or application on that page. Choose a different result or paste the employer’s application link.',
  };
}

final jobApplyLabel = RegExp(
  r'^(?:(?:easy\s+)?apply(?:\s+(?:now|here|on (?:the )?company (?:site|website)|for (?:this|the) (?:job|position|role)))?|start (?:your |an? )?application|submit (?:your |an? )?application|continue (?:your |the )?application)(?:\s*[»›→.!])?$',
  caseSensitive: false,
);
final _jobContext = RegExp(
  r'\b(?:jobs?|careers?|jobposting|vacanc(?:y|ies)|job description|open positions?|employment|(?:job|employment) application|apply for (?:this|the) (?:job|role|position))\b',
  caseSensitive: false,
);
final _jobPath = RegExp(
  r'/(?:jobs?|careers?|vacanc(?:y|ies)|positions?|apply|application)(?:/|$)',
  caseSensitive: false,
);

bool looksLikeJobPostingUrl(Uri url) {
  final parts = url.pathSegments.where((part) => part.isNotEmpty).toList();
  final host = url.host;
  if (host == 'boards.greenhouse.io' || host == 'job-boards.greenhouse.io') {
    return parts.length >= 3 && parts[1] == 'jobs';
  }
  if (host == 'jobs.lever.co' ||
      host == 'jobs.ashbyhq.com' ||
      host == 'apply.workable.com' ||
      host == 'jobs.smartrecruiters.com' ||
      host == 'careers.smartrecruiters.com') {
    return parts.length >= 2;
  }
  if (host == 'jobs.jobvite.com') {
    return parts.length >= 3 && parts[1] == 'job';
  }
  if (host == 'golangprojects.com' || host == 'www.golangprojects.com') {
    return RegExp(
      r'^/golang-go-job-[a-z0-9]+-.+\.html$',
      caseSensitive: false,
    ).hasMatch(url.path);
  }
  if (host == 'linkedin.com' || host.endsWith('.linkedin.com')) {
    return url.path.startsWith('/jobs/view/') && parts.length >= 3;
  }
  if (host == 'indeed.com' || host.endsWith('.indeed.com')) {
    return url.path == '/viewjob' &&
        url.queryParameters['jk']?.isNotEmpty == true;
  }
  if (host.endsWith('.myworkdayjobs.com')) {
    return url.path.contains('/job/') && parts.length >= 3;
  }
  return false;
}

Future<SourceInput> collectJobResearch(
  ResearchRequest search,
  WebServices services,
  StopSignal signal, {
  String? relevanceTerms,
  int page = 1,
  Set<String> excludedLinks = const {},
}) async {
  final query = checkedSearch(search.input);
  const boards =
      '(site:jobs.lever.co OR site:job-boards.greenhouse.io OR site:jobs.ashbyhq.com)';
  if (query.length + boards.length < 160 &&
      !query.contains(RegExp(r'\bsite:', caseSensitive: false))) {
    try {
      final source = await collectResearch(
        ResearchRequest(ResearchKind.web, '$query $boards', followPages: true),
        signal,
        services: services,
        jobListings: true,
        relevanceTerms: relevanceTerms ?? query,
        searchPage: page,
        excludedLinks: excludedLinks,
      );
      final individual = source.links
          .where((link) => looksLikeJobPostingUrl(Uri.parse(link)))
          .toList();
      if (individual.isNotEmpty) {
        return SourceInput(
          source.title,
          source.origin,
          source.kind,
          source.content,
          links: individual,
        );
      }
    } on RequestFailure {
      signal.check();
    } on FormatException {
      signal.check();
    }
  }
  return collectResearch(
    search,
    signal,
    services: services,
    jobListings: true,
    relevanceTerms: relevanceTerms,
    searchPage: page,
    excludedLinks: excludedLinks,
  );
}

Future<JobPagePreview> inspectJobPage(Uri url, StopSignal signal) async {
  try {
    final (body, isHtml) = await fetchPublicDocument(
      url,
      signal,
      maxBytes: 2 * 1024 * 1024,
    );
    if (!isHtml) return JobPagePreview(JobPageKind.unrelated, url.host);
    return describeJobPage(url, body);
  } on RequestFailure catch (error) {
    signal.check();
    if (looksLikeJobPostingUrl(url) &&
        error.status != 404 &&
        error.status != 410) {
      return JobPagePreview(JobPageKind.browserCheck, url.host);
    }
    rethrow;
  }
}

JobPagePreview describeJobPage(Uri url, String markup) {
  final doc = html.parse(markup);
  String clean(String value) =>
      redact(clip(value.replaceAll(RegExp(r'\s+'), ' ').trim(), 160));
  final title = clean(
    doc.querySelector('h1')?.text ??
        doc.querySelector('title')?.text ??
        url.host,
  );
  final pageTitle = clean(doc.querySelector('title')?.text ?? '');
  final jobSchema = doc
      .querySelectorAll('script[type="application/ld+json"]')
      .take(12)
      .any(
        (script) => RegExp(
          r'"@type"\s*:\s*(?:\[\s*)?"JobPosting"',
          caseSensitive: false,
        ).hasMatch(script.text),
      );
  for (final item in doc.querySelectorAll(
    'script, style, template, nav, footer, [hidden], [inert], [aria-hidden="true"]',
  )) {
    item.remove();
  }
  final main = doc.querySelector('main, article, [role="main"]') ?? doc.body;
  if (main == null) return JobPagePreview(JobPageKind.unrelated, title);
  final summary = clip(main.text, 18000);
  final jobPage =
      jobSchema ||
      looksLikeJobPostingUrl(url) ||
      _jobContext.hasMatch('$title $pageTitle') ||
      _jobPath.hasMatch(url.path);
  final formHeading = RegExp(
    r'\b(?:apply|application|candidate information|resume|curriculum vitae)\b',
    caseSensitive: false,
  );
  final identity = RegExp(
    r'\b(?:first name|last name|full name|e-?mail|phone|resume|curriculum vitae|cover letter)\b',
    caseSensitive: false,
  );
  final jobForm = main.querySelectorAll('form, [role="form"]').take(16).any((
    form,
  ) {
    if (form.querySelector('input[type="password"]') != null) return false;
    final name =
        '${form.id} ${form.attributes['aria-label'] ?? ''} ${form.querySelector('legend, h1, h2, h3')?.text ?? ''}';
    final submit = form.querySelector(
      'button[type="submit"], input[type="submit"]',
    );
    final fields = form.querySelectorAll(
      'input:not([type="hidden"]), textarea, select',
    );
    final labels = form
        .querySelectorAll('label')
        .map((label) => label.text)
        .join(' ');
    return fields.length >= 2 &&
        (formHeading.hasMatch(
              '$title $name ${submit?.text ?? ''} ${submit?.attributes['value'] ?? ''}',
            ) ||
            form.querySelector('input[type="file"]') != null) &&
        (identity.hasMatch(labels) ||
            fields.any((field) => field.attributes['type'] == 'email'));
  });
  if (jobPage && jobForm) return JobPagePreview(JobPageKind.application, title);
  final actions = main
      .querySelectorAll('a, button, [role="button"]')
      .take(150)
      .where(
        (action) => jobApplyLabel.hasMatch(
          clean(
            action.text.isEmpty
                ? action.attributes['aria-label'] ?? ''
                : action.text,
          ),
        ),
      )
      .toList();
  final destinations = actions
      .map((action) => action.attributes['href'])
      .whereType<String>()
      .toSet();
  if (!jobSchema && destinations.length > 2) {
    return JobPagePreview(JobPageKind.listings, title);
  }
  if (jobSchema ||
      (actions.isNotEmpty && (jobPage || _jobContext.hasMatch(summary)))) {
    return JobPagePreview(JobPageKind.posting, title);
  }
  final login = RegExp(
    r'\b(?:sign[ -]?in|log[ -]?in|sign[ -]?on)\b',
    caseSensitive: false,
  ).hasMatch('$title $pageTitle');
  if (looksLikeJobPostingUrl(url) &&
      (login || main.querySelector('input[type="password"]') != null)) {
    return JobPagePreview(JobPageKind.signIn, title);
  }
  if (looksLikeJobPostingUrl(url)) {
    return JobPagePreview(JobPageKind.browserCheck, title);
  }
  if (jobPage) return JobPagePreview(JobPageKind.listings, title);
  return JobPagePreview(JobPageKind.unrelated, title);
}
