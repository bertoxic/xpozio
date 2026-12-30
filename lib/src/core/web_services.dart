import 'dart:convert';
import 'dart:io';

import 'transport.dart';
import 'types.dart';

class WebServices {
  const WebServices({
    this.searxng = '',
    this.crawl4ai = '',
    this.javascriptResearch = false,
  });

  factory WebServices.fromJson(Json data) => WebServices(
    searxng: data['searxng'] as String? ?? '',
    crawl4ai: data['crawl4ai'] as String? ?? '',
    javascriptResearch: data['javascriptResearch'] == true,
  );

  final String searxng;
  final String crawl4ai;
  final bool javascriptResearch;

  Json toJson() => {
    'searxng': _base(searxng)?.toString() ?? '',
    'crawl4ai': _base(crawl4ai)?.toString() ?? '',
    if (javascriptResearch) 'javascriptResearch': true,
  };

  static Uri? _base(String value) {
    if (value.trim().isEmpty) return null;
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.pathSegments.any((part) => part == '..' || part == '.') ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                (uri.host == 'localhost' || isLoopbackHost(uri.host))))) {
      throw const FormatException(
        'Use an HTTPS service URL or localhost HTTP, without credentials or a query.',
      );
    }
    return uri.replace(
      host: uri.host == 'localhost' ? '127.0.0.1' : uri.host,
      path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
    );
  }

  static Uri? _route(String value, String route) {
    final base = _base(value);
    if (base == null || base.pathSegments.lastOrNull == route) return base;
    return base.replace(path: '${base.path}/$route');
  }

  Future<List<Json>> search(
    String query,
    StopSignal signal, {
    int page = 1,
  }) async {
    final endpoint = _route(searxng, 'search');
    if (endpoint == null) return const [];
    final response = await request(
      endpoint.replace(
        queryParameters: {
          'q': query,
          'format': 'json',
          'safesearch': '2',
          'categories': 'general',
          if (page > 1) 'pageno': '$page',
        },
      ),
      token: Platform.environment['XPOZIO_SEARXNG_TOKEN'],
      signal: signal,
      maxBytes: 700000,
      timeout: const Duration(seconds: 8),
    );
    final rows = object(jsonDecode(utf8.decode(response.body)))['results'];
    if (rows is! List) {
      throw const FormatException(
        'SearXNG did not return JSON search results.',
      );
    }
    return rows.take(40).whereType<Json>().toList();
  }

  Future<String> markdown(Uri publicUrl, StopSignal signal) async {
    final endpoint = _route(crawl4ai, 'md');
    if (endpoint == null) return '';
    final response = await request(
      endpoint,
      body: {'url': publicUrl.toString()},
      token: Platform.environment['XPOZIO_CRAWL4AI_TOKEN'],
      signal: signal,
      maxBytes: 700000,
      timeout: const Duration(seconds: 12),
    );
    final result = object(jsonDecode(utf8.decode(response.body)));
    final markdown = result['markdown'];
    if (result['success'] == false ||
        markdown is! String ||
        markdown.trim().isEmpty) {
      throw const FormatException('Crawl4AI returned no readable page text.');
    }
    return markdown.trim();
  }
}
