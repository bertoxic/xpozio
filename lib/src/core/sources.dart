import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import 'transport.dart';
import 'types.dart';
import 'web_services.dart';

class SourceInput {
  const SourceInput(
    this.title,
    this.origin,
    this.kind,
    this.content, {
    this.links = const [],
    this.linkPreviews = const [],
  });

  final String title;
  final String origin;
  final String kind;
  final String content;
  final List<String> links;
  final List<Json> linkPreviews;
}

String checkedSearch(String input) {
  final query = requiredText({'search terms': input}, 'search terms', max: 160);
  if (redact(query) != query) {
    throw const FormatException('Remove credentials from the search terms.');
  }
  return query;
}

ResearchRequest? suggestResearch(
  String objective, {
  bool defaultToWeb = false,
}) {
  final text = objective.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (defaultToWeb &&
      (redact(text) != text ||
          text.contains('[redacted]') ||
          RegExp(
            r'(?:\b[A-Za-z]:\\|\bfile://|\\\\[^\s\\]+\\)',
            caseSensitive: false,
          ).hasMatch(text))) {
    return null;
  }
  final link = RegExp(
    r'https://[^\s<>]+',
    caseSensitive: false,
  ).firstMatch(text);
  if (link != null) {
    final url = link[0]!.replaceFirst(RegExp(r'[),.!]+$'), '');
    try {
      final browser = RegExp(
        r'\b(?:browser|browse|navigate|follow links)\b',
        caseSensitive: false,
      ).hasMatch(text);
      return ResearchRequest(
        browser ? ResearchKind.browser : ResearchKind.page,
        publicAddress(url).toString(),
      );
    } on FormatException {
      return null;
    }
  }
  final aroundNews = RegExp(
    r'\b(?:news|headlines|coverage|updates)\s+(?:on|about|for|of|regarding)\s+(.+)',
    caseSensitive: false,
  ).firstMatch(text);
  final news =
      aroundNews != null ||
      RegExp(r'\b(news|headlines)\b', caseSensitive: false).hasMatch(text);
  final jobs = RegExp(
    r'\b(?:find|look for|search|seach|list|research|show me|browse)\b.{0,100}\b(?:jobs?|job listings?|job boards?|(?:backend|frontend|engineering|developer|remote) roles?|job openings?)\b',
    caseSensitive: false,
  ).hasMatch(text);
  final requestedLinks = RegExp(
    r'^(?:(?:please\s+)?(?:i (?:need|want)|give me|show me|find|list|send me|provide(?: me with)?)\s+)?'
    r'(?:(?:about|at least|up to)\s+)?(?:\d+\s+)?(?:some\s+)?links?\s+(?:to|for)\s+(.+)',
    caseSensitive: false,
  ).firstMatch(text)?[1];
  final web = RegExp(
    r'\b(?:search|seach|look up|browse|research|on the web|online|on the internet|latest|current|today)\b|'
    r'^\s*(?:please\s+)?(?:google|bing)\s+\S|'
    r'\b(?:open|launch|use|from|in|via|with|using)\s+(?:the\s+)?(?:web browser|browser|google chrome|chrome|microsoft edge)\b',
    caseSensitive: false,
  ).hasMatch(text);
  if (!defaultToWeb && !news && !web && !jobs && requestedLinks == null) {
    return null;
  }
  final searchClause = RegExp(
    r'\b(?:search|seach)(?:\s+(?:the web|online|the internet|in the browser))?\s+for\s+(.+)|'
    r'(?:^|\b(?:and|then)\s+)(?:please\s+)?(?:browse for|look up|look for|google|bing)\s+(.+)',
    caseSensitive: false,
  ).firstMatch(text);
  var query =
      aroundNews?[1] ??
      searchClause?[1] ??
      searchClause?[2] ??
      requestedLinks ??
      text.replaceFirst(
        RegExp(
          r'^(?:please\s+)?(?:find|search|seach|look up|look for|browse|research|list|show me|tell me|explain|what (?:is|are))\s+(?:(?:the web|online|the internet)(?:\s+for)?\s+)?',
          caseSensitive: false,
        ),
        '',
      );
  query = query
      .replaceFirst(
        RegExp(
          r'\s+(?:from|using|in|on)\s+(?:the\s+)?(?:browser|web|internet|chrome|google chrome|microsoft edge).*$',
          caseSensitive: false,
        ),
        '',
      )
      .replaceFirst(
        RegExp(
          r'\s*[,;]?\s+(?:and|then)\s+(?:write|save|compile|create|export|put|summarize|make)\b.*$',
          caseSensitive: false,
        ),
        '',
      )
      .replaceFirst(RegExp(r'[.,?!]+$'), '')
      .trim();
  if (requestedLinks != null) {
    query = query
        .replaceFirst(
          RegExp(r'^(?:valid|working|verified)\s+', caseSensitive: false),
          '',
        )
        .replaceFirst(
          RegExp(
            r'\s+(?:about|roughly|around|at least|up to)\s+\d+(?:\s+of them)?$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
  }
  if (jobs) {
    query = query.replaceFirst(
      RegExp(
        r'^(?:(?:up to|at least)\s+)?[1-9]\d{0,2}\s+',
        caseSensitive: false,
      ),
      '',
    );
  }
  if (jobs &&
      !RegExp(
        r'\b(?:jobs?|openings?|postings?|listings?)\b',
        caseSensitive: false,
      ).hasMatch(query)) {
    query = '$query job listings';
  }
  if (query.isEmpty) return null;
  return ResearchRequest(
    news ? ResearchKind.news : ResearchKind.web,
    clip(query, 160),
  );
}

ResearchRequest validateResearch(ResearchRequest request) => ResearchRequest(
  request.kind,
  request.kind == ResearchKind.page || request.kind == ResearchKind.browser
      ? publicAddress(request.input).toString()
      : checkedSearch(request.input),
  followPages:
      {ResearchKind.web, ResearchKind.news}.contains(request.kind) &&
      request.followPages,
);

Uri searchBrowserAddress(
  ResearchRequest research, {
  bool jobListings = false,
}) => Uri.https(
  research.kind == ResearchKind.news ? 'www.bing.com' : 'duckduckgo.com',
  research.kind == ResearchKind.news ? '/news/search' : '/',
  {'q': checkedSearch(research.input), if (jobListings) 'kp': '1'},
);

Future<SourceInput> collectResearch(
  ResearchRequest approved,
  StopSignal signal, {
  WebServices services = const WebServices(),
  bool jobListings = false,
  String? relevanceTerms,
  int searchPage = 1,
  Set<String> excludedLinks = const {},
}) {
  final checked = validateResearch(approved);
  return switch (checked.kind) {
    ResearchKind.web => _findWeb(
      checked.input,
      signal,
      services,
      jobListings,
      relevanceTerms,
      searchPage,
      excludedLinks,
    ),
    ResearchKind.news => findNews(checked.input, signal: signal),
    ResearchKind.page || ResearchKind.browser => capturePage(
      checked.input,
      signal: signal,
      services: services,
    ),
  };
}

Future<SourceInput> findNews(String input, {StopSignal? signal}) =>
    _findBing(input, news: true, signal: signal);

const _searchOrigins = {
  'DuckDuckGo web search',
  'Bing web search',
  'Bing News',
  'SearXNG web search',
};

bool isSearchOrigin(String origin) => _searchOrigins.contains(origin);

final _jobQuery = RegExp(
  r'\b(?:jobs?|hiring|careers?|vacanc(?:y|ies)|employment|(?:backend|frontend|fullstack|developer|engineer)\s+(?:roles?|positions?|openings?))\b',
);
final _jobTerms = RegExp(
  r'\b(?:jobs?|hir(?:e|ing)|careers?|vacanc(?:y|ies)|openings?|roles?|positions?|employ(?:ment|ers?))\b',
);
const _searchStopWords = {
  'and',
  'the',
  'for',
  'with',
  'from',
  'about',
  'all',
  'any',
  'best',
  'current',
  'latest',
  'new',
  'recent',
  'today',
  'find',
  'search',
  'list',
  'listings',
  'postings',
  'boards',
  'sites',
  'websites',
  'online',
  'near',
  'me',
};

String _searchText(String text) => text.toLowerCase().replaceAllMapped(
  RegExp(r'\b(back|front)[\s-]+end\b|\b(full)[\s-]+stack\b'),
  (match) => match[2] == null ? '${match[1]}end' : 'fullstack',
);

class _WebRelevance {
  _WebRelevance(String query, {required bool jobListings})
    : this._normalized(_searchText(query), jobListings);

  _WebRelevance._normalized(String query, this.jobListings)
    : needsJobListing = jobListings || _jobQuery.hasMatch(query),
      topics = _tokens(query).difference(_searchStopWords) {
    if (needsJobListing) topics.removeWhere(_jobTerms.hasMatch);
  }

  final bool jobListings;
  final bool needsJobListing;
  final Set<String> topics;

  static Set<String> _tokens(String text) => RegExp(
    r'[\p{L}\p{N}]+',
    unicode: true,
  ).allMatches(text).map((match) => match[0]!).toSet();

  bool accepts(String title, String snippet, Uri address) {
    if (jobListings &&
        !_jobQuery.hasMatch(
          _searchText(
            '$title ${address.host} ${address.pathSegments.join(' ')}',
          ),
        ) &&
        !RegExp(
          r'\b(?:job description|apply (?:now|for (?:this|the) (?:job|role|position))|job posting)\b',
          caseSensitive: false,
        ).hasMatch(snippet)) {
      return false;
    }
    final result = _searchText(
      '$title $snippet ${address.host} ${address.pathSegments.join(' ')}',
    );
    if (needsJobListing && !_jobTerms.hasMatch(result)) return false;
    if (topics.isEmpty) return true;
    final words = _tokens(result);
    final requiredRole = topics.intersection({
      'backend',
      'frontend',
      'fullstack',
    });
    if (needsJobListing &&
        requiredRole.isNotEmpty &&
        requiredRole.intersection(words).isEmpty) {
      return false;
    }
    final matching = topics.intersection(words).length;
    return matching >= (topics.length >= 3 ? 2 : 1);
  }
}

Future<SourceInput> _findWeb(
  String query,
  StopSignal signal,
  WebServices services,
  bool jobListings,
  String? relevanceTerms,
  int page,
  Set<String> excludedLinks,
) async {
  final relevance = _WebRelevance(
    relevanceTerms ?? query,
    jobListings: jobListings,
  );
  if (services.searxng.isNotEmpty) {
    try {
      final rows = await services.search(query, signal, page: page);
      return _webResults(
        'SearXNG web search',
        query,
        relevance,
        rows.map(
          (row) => (
            row['title'] is String ? row['title'] as String : '',
            row['url'] is String ? row['url'] as String : '',
            row['content'] is String ? row['content'] as String : '',
          ),
        ),
        excludedLinks,
      );
    } on RequestFailure {
      signal.check();
      if (page > 1) rethrow;
    } on FormatException {
      signal.check();
      if (page > 1) rethrow;
    }
  }
  if (page > 1) {
    throw const FormatException('Search pagination requires SearXNG.');
  }
  try {
    return await _findDuckDuckGo(query, relevance, signal, excludedLinks);
  } on RequestFailure {
    signal.check();
  } on FormatException {
    signal.check();
  }
  return _findBing(
    query,
    news: false,
    signal: signal,
    relevance: relevance,
    excludedLinks: excludedLinks,
  );
}

Future<SourceInput> _findDuckDuckGo(
  String query,
  _WebRelevance relevance,
  StopSignal signal,
  Set<String> excludedLinks,
) async {
  const service = 'DuckDuckGo web search';
  final address = Uri.https('html.duckduckgo.com', '/html/', {
    'q': query,
    if (relevance.jobListings) 'kp': '1',
  });
  final packet = await request(
    address,
    signal: signal,
    maxBytes: 700000,
    accept: 'text/html',
    headers: {
      HttpHeaders.userAgentHeader: 'Xpozio/1.0',
      HttpHeaders.acceptLanguageHeader: Platform.localeName
          .split('.')
          .first
          .replaceAll('_', '-'),
    },
  );
  final document = html.parse(utf8.decode(packet.body, allowMalformed: true));
  final rows = <(String, String, String)>[];
  for (final result in document.querySelectorAll('.result__body').take(40)) {
    final anchor = result.querySelector('.result__a');
    final href = anchor?.attributes['href'];
    final title = anchor?.text ?? '';
    if (href == null || href.isEmpty || title.isEmpty) continue;
    final snippet = result.querySelector('.result__snippet')?.text ?? '';
    try {
      final link = address.resolve(href);
      final isProviderLink =
          link.host == 'duckduckgo.com' || link.host == address.host;
      if (isProviderLink && link.path != '/l/') continue;
      final publisher = isProviderLink
          ? link.queryParameters['uddg'] ?? ''
          : link.toString();
      rows.add((title, publisher, snippet));
    } on FormatException {
      continue;
    }
  }
  return _webResults(service, query, relevance, rows, excludedLinks);
}

SourceInput _webResults(
  String service,
  String query,
  _WebRelevance relevance,
  Iterable<(String, String, String)> rows,
  Set<String> excludedLinks,
) {
  final results = <String>[];
  final links = <String>{};
  String clean(String text, int max) =>
      clip(text.replaceAll(RegExp(r'\s+'), ' ').trim(), max);
  for (final (rawTitle, rawLink, rawSnippet) in rows) {
    final title = clean(rawTitle, 200);
    final snippet = clean(rawSnippet, 320);
    final Uri publisher;
    try {
      publisher = publicAddress(rawLink);
    } on FormatException {
      continue;
    }
    if (title.isEmpty ||
        excludedLinks.contains(publisher.toString()) ||
        !relevance.accepts(title, snippet, publisher) ||
        !links.add(publisher.toString())) {
      continue;
    }
    results.add(
      [
        title,
        publisher.host,
        publisher.toString(),
        if (snippet.isNotEmpty) snippet,
      ].join('\n'),
    );
    if (results.length == (relevance.jobListings ? 16 : 8)) break;
  }
  if (results.isEmpty) {
    throw FormatException('$service returned no matching public results.');
  }
  return SourceInput(
    'Web search · $query',
    service,
    'web',
    '$service results for "$query". The entries contain titles and snippets.\n\n${results.join('\n\n')}',
    links: links.toList(),
  );
}

Future<SourceInput> _findBing(
  String input, {
  required bool news,
  StopSignal? signal,
  _WebRelevance? relevance,
  Set<String> excludedLinks = const {},
}) async {
  final query = checkedSearch(input);
  final service = news ? 'Bing News' : 'Bing web search';
  final uri = Uri.https('www.bing.com', news ? '/news/search' : '/search', {
    'q': query,
    'format': 'rss',
    if (news) 'qft': 'interval="8"',
  });
  final packet = await request(
    uri,
    signal: signal,
    maxBytes: 200000,
    accept: 'application/xml, application/rss+xml',
  );
  final xml = utf8.decode(packet.body, allowMalformed: true);
  if (xml.contains('<!DOCTYPE')) {
    throw const FormatException('Bing returned unsupported XML.');
  }
  final XmlDocument document;
  try {
    document = XmlDocument.parse(xml);
  } on XmlException {
    throw const FormatException('Bing returned an unreadable search response.');
  }
  final cutoff = DateTime.now().toUtc().subtract(const Duration(days: 7));
  final seen = <String>{};
  final articles = <(DateTime?, String, String)>[];
  for (final item in document.findAllElements('item').take(40)) {
    String field(String fieldName) =>
        item.childElements
            .where((element) => element.name.local.toLowerCase() == fieldName)
            .firstOrNull
            ?.innerText
            .trim() ??
        '';
    DateTime? published;
    try {
      published = HttpDate.parse(field('pubdate')).toUtc();
    } on FormatException {
      published = null;
    } on HttpException {
      published = null;
    }
    if (news &&
        (published == null ||
            published.isBefore(cutoff) ||
            published.isAfter(DateTime.now().toUtc()))) {
      continue;
    }
    final rawLink = Uri.tryParse(field('link'));
    if (rawLink == null) continue;
    final publisherUrl =
        rawLink.host == 'www.bing.com' && rawLink.path == '/news/apiclick.aspx'
        ? rawLink.queryParameters['url']
        : rawLink.toString();
    final Uri article;
    try {
      article = publicAddress(publisherUrl ?? '');
    } on FormatException {
      continue;
    }
    final title = clip(field('title'), 200);
    if (title.isEmpty) continue;
    final publisher = clip(field('source'), 90);
    final snippet = clip(
      html.parseFragment(field('description')).text?.trim() ?? '',
      320,
    );
    if (excludedLinks.contains(article.toString()) ||
        relevance?.accepts(title, snippet, article) == false ||
        !seen.add(article.toString())) {
      continue;
    }
    final date = published?.toIso8601String().substring(0, 10);
    articles.add((
      published,
      [
        title,
        [
          publisher.isEmpty ? article.host : publisher,
          if (news && date != null) '$date UTC',
        ].join(' · '),
        article.toString(),
        if (snippet.isNotEmpty) snippet,
      ].join('\n'),
      article.toString(),
    ));
  }
  if (articles.isEmpty) {
    throw FormatException(
      news
          ? 'No news results from the last seven days were returned for those terms.'
          : 'No matching public web results were returned for those terms.',
    );
  }
  if (news) articles.sort((a, b) => b.$1!.compareTo(a.$1!));
  final list = articles.take(8).map((item) => item.$2).join('\n\n');
  return SourceInput(
    '${news ? 'News' : 'Web search'} · $query',
    service,
    'web',
    '$service results${news ? ' from the last seven days' : ''} for "$query". The entries contain titles and snippets.\n\n$list',
    links: articles.take(8).map((item) => item.$3).toList(),
  );
}

const sourceExtensions = [
  'txt',
  'md',
  'csv',
  'tsv',
  'json',
  'xml',
  'yaml',
  'yml',
  'html',
  'dart',
  'py',
  'js',
  'ts',
  'rs',
  'go',
  'java',
  'kt',
  'cpp',
  'h',
  'sql',
];

Future<SourceInput> readLocalSource(
  String name,
  Stream<List<int>> bytes,
) async {
  final extension = name.split('.').last.toLowerCase();
  if (!sourceExtensions.contains(extension)) {
    throw const FormatException(
      'Choose a supported text, table, or source-code file.',
    );
  }
  final buffer = StringBuffer();
  await for (final chunk in utf8.decoder.bind(bytes)) {
    buffer.write(chunk);
    if (buffer.length > 180000) {
      throw const FormatException(
        'This text source exceeds 180,000 characters.',
      );
    }
  }
  final text = buffer.toString();
  return SourceInput(
    name,
    name,
    'file',
    extension == 'html' ? _extract(text).$2 : text,
  );
}

Uri publicAddress(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      !RegExp(
        r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$',
      ).hasMatch(uri.host) ||
      input.length > 2048) {
    throw const FormatException('Enter a public HTTPS page URL.');
  }
  return uri.removeFragment();
}

bool _publicIpv4(InternetAddress ip) {
  final [a, b, c, _] = ip.rawAddress;
  return a > 0 &&
      a < 224 &&
      !ip.isLoopback &&
      !ip.isLinkLocal &&
      a != 10 &&
      !(a == 100 && b >= 64 && b <= 127) &&
      !(a == 172 && b >= 16 && b <= 31) &&
      !(a == 192 && (b == 0 || b == 168 || (b == 88 && c == 99))) &&
      !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
      !(a == 203 && b == 0 && c == 113);
}

Future<InternetAddress> _publicIpv4Address(Uri uri, StopSignal? signal) async {
  signal?.check();
  final List<InternetAddress> addresses;
  try {
    addresses = await InternetAddress.lookup(
      uri.host,
      type: InternetAddressType.IPv4,
    ).timeout(const Duration(seconds: 6));
  } on SocketException {
    throw const RequestFailure('The public address could not be resolved.');
  } on TimeoutException {
    throw const RequestFailure('The public address lookup timed out.');
  }
  if (addresses.isEmpty || addresses.any((address) => !_publicIpv4(address))) {
    throw const FormatException(
      'The site must resolve to a public IPv4 address.',
    );
  }
  signal?.check();
  return addresses.first;
}

Future<void> verifyPublicWebHost(Uri uri, StopSignal signal) async {
  await _publicIpv4Address(publicAddress(uri.toString()), signal);
}

Future<Packet> _publicPacket(
  Uri uri,
  StopSignal? signal, {
  required String accept,
  required int maxBytes,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final pinned = await _publicIpv4Address(uri, signal);
  return request(
    uri,
    signal: signal,
    pinnedAddress: pinned,
    accept: accept,
    maxBytes: maxBytes,
    timeout: timeout,
  );
}

Future<({String name, Uint8List bytes})> downloadPublicFile(
  String input,
  StopSignal signal,
) async {
  final uri = publicAddress(input);
  final packet = await _publicPacket(
    uri,
    signal,
    accept: '*/*',
    maxBytes: 16 * 1024 * 1024,
    timeout: const Duration(seconds: 35),
  );
  final leaf = uri.pathSegments.lastOrNull ?? '';
  final proposed = clip(
    leaf.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_'),
    120,
  ).replaceFirst(RegExp(r'^[.]+'), '').replaceFirst(RegExp(r'[.]+$'), '');
  final reserved = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
    caseSensitive: false,
  ).hasMatch(proposed);
  return (
    name: proposed.isEmpty || reserved ? 'download.bin' : proposed,
    bytes: packet.body,
  );
}

Future<String> fetchPublicPluginJson(Uri uri, StopSignal signal) async {
  final packet = await _publicPacket(
    publicAddress(uri.toString()),
    signal,
    accept: 'application/json',
    maxBytes: 128 * 1024,
  );
  final mime = packet.type?.mimeType.toLowerCase() ?? '';
  if (mime != 'application/json' && !mime.endsWith('+json')) {
    throw const FormatException('The tool endpoint did not return JSON.');
  }
  final value = jsonDecode(utf8.decode(packet.body));
  if (value is! Map && value is! List) {
    throw const FormatException(
      'The tool endpoint must return a JSON object or array.',
    );
  }
  return redact(const JsonEncoder.withIndent('  ').convert(value));
}

Future<(String, bool)> fetchPublicDocument(
  Uri uri,
  StopSignal? signal, {
  int maxBytes = 700000,
}) async {
  final packet = await _publicPacket(
    uri,
    signal,
    accept: 'text/html, text/plain, text/markdown',
    maxBytes: maxBytes,
  );
  final mime = packet.type?.mimeType.toLowerCase();
  if (!{
    'text/html',
    'text/plain',
    'text/markdown',
    'application/xhtml+xml',
  }.contains(mime)) {
    throw const FormatException(
      'The page did not return supported text or HTML.',
    );
  }
  final encoding = Encoding.getByName(packet.type?.charset ?? 'utf-8') ?? utf8;
  final raw = encoding == utf8
      ? utf8.decode(packet.body, allowMalformed: true)
      : encoding.decode(packet.body);
  final isHtml = mime == 'text/html' || mime == 'application/xhtml+xml';
  return (raw, isHtml);
}

Future<SourceInput> capturePage(
  String input, {
  StopSignal? signal,
  WebServices services = const WebServices(),
  bool collectLinks = false,
}) async {
  final uri = publicAddress(input);
  final provenance = Uri(
    scheme: 'https',
    host: uri.host,
    path: uri.path,
  ).toString();
  if (!collectLinks &&
      services.crawl4ai.isNotEmpty &&
      !uri.hasQuery &&
      redact(uri.toString()) == uri.toString()) {
    try {
      await _publicIpv4Address(uri, signal);
      final markdown = await services.markdown(uri, signal ?? StopSignal());
      final title = RegExp(
        r'^#\s+(.+)$',
        multiLine: true,
      ).firstMatch(markdown)?[1];
      if (markdown.isNotEmpty) {
        return SourceInput(
          clip(title ?? uri.host, 180),
          provenance,
          'web',
          clip(markdown, 180000),
        );
      }
    } on RequestFailure {
      signal?.check();
    } on FormatException {
      signal?.check();
    }
  }
  final (raw, isHtml) = await fetchPublicDocument(uri, signal);
  final document = isHtml ? html.parse(raw) : null;
  final (title, body) = document == null ? ('', raw) : _documentText(document);
  final previews = <Json>[];
  if (collectLinks && document != null) {
    final main =
        document.querySelector('main, article, [role="main"]') ?? document.body;
    final seen = <String>{};
    for (final anchor
        in main?.querySelectorAll('a[href]') ?? const <dom.Element>[]) {
      final label = anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (label.isEmpty) continue;
      try {
        final destination = publicAddress(
          uri.resolve(anchor.attributes['href']!).toString(),
        );
        if (destination == uri || !seen.add(destination.toString())) continue;
        var card = anchor.parent;
        var context = label;
        for (
          var depth = 0;
          depth < 4 && card != null && card != main;
          depth++
        ) {
          final candidate = card.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (candidate.length > 1200) break;
          if (candidate.length > context.length) context = candidate;
          if (const {'article', 'li', 'tr'}.contains(card.localName) ||
              card.className.toLowerCase().contains('job')) {
            break;
          }
          card = card.parent;
        }
        final nextPage =
            destination.origin == uri.origin &&
            ((anchor.attributes['rel'] ?? '')
                    .toLowerCase()
                    .split(RegExp(r'\s+'))
                    .contains('next') ||
                RegExp(r'^\d+$').hasMatch(label) &&
                    (RegExp(
                          r'(?:page|list)[-_/]\d+(?:\.html)?/?$',
                          caseSensitive: false,
                        ).hasMatch(destination.path) ||
                        destination.queryParameters.containsKey('page')));
        previews.add({
          'url': destination.toString(),
          'title': clip(label, 200),
          'excerpt': clip(context, 600),
          if (nextPage) 'next_page': true,
        });
        if (previews.length >= 160) break;
      } on FormatException {
        continue;
      }
    }
  }
  return SourceInput(
    title.isEmpty ? uri.host : title,
    provenance,
    'web',
    clip(body, 180000),
    linkPreviews: previews,
  );
}

(String, String) _extract(String input) => _documentText(html.parse(input));

(String, String) _documentText(dom.Document document) {
  final title = document.querySelector('title')?.text.trim() ?? '';
  for (final item in document.querySelectorAll(
    'script, style, noscript, svg, template, iframe, input, form, [hidden], [aria-hidden="true"]',
  )) {
    item.remove();
  }
  final main =
      document.querySelector('main, article, [role="main"]') ?? document.body;
  if (main == null) return (title, '');
  for (final element in main.querySelectorAll(
    'p, h1, h2, h3, h4, li, tr, pre, br, blockquote',
  )) {
    element.nodes.add(dom.Text('\n'));
  }
  final text = main.text
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
  return (title, text);
}
