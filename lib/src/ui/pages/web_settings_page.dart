import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/transport.dart';
import '../../core/web_services.dart';
import '../controller.dart';
import '../design.dart';

class WebSettingsPage extends StatefulWidget {
  const WebSettingsPage({
    super.key,
    required this.control,
    required this.message,
  });

  final Controller control;
  final ValueChanged<String> message;

  @override
  State<WebSettingsPage> createState() => _WebSettingsPageState();
}

class _WebSettingsPageState extends State<WebSettingsPage> {
  late final _search = TextEditingController(
    text: widget.control.store.webServices.searxng,
  );
  late final _crawl = TextEditingController(
    text: widget.control.store.webServices.crawl4ai,
  );
  StopSignal? _testSignal;
  String? _searchStatus;
  String? _crawlStatus;
  late bool _javascriptResearch =
      widget.control.store.webServices.javascriptResearch;

  WebServices get _draft => WebServices(
    searxng: _search.text,
    crawl4ai: _crawl.text,
    javascriptResearch: _javascriptResearch,
  );

  void _save() {
    try {
      widget.control.store.saveWebServices(_draft);
      widget.message('Web settings saved.');
    } on FormatException catch (error) {
      widget.message(readableError(error));
    }
  }

  Future<void> _test({required bool search}) async {
    final signal = StopSignal();
    setState(() => _testSignal = signal);
    String status;
    try {
      if (search) {
        final results = await _draft.search('IANA reserved domains', signal);
        if (results.isEmpty) {
          throw const FormatException(
            'No search results returned. Check the URL and enable JSON output in SearXNG.',
          );
        }
        status = 'Connected. SearXNG returned search results.';
      } else {
        final text = await _draft.markdown(
          Uri.https('example.com', '/'),
          signal,
        );
        if (text.isEmpty) {
          throw const FormatException('Enter your Crawl4AI service URL first.');
        }
        status = 'Connected. Crawl4AI returned page text.';
      }
    } catch (error) {
      status = readableError(error);
    }
    if (!mounted || _testSignal != signal) return;
    setState(() {
      _testSignal = null;
      if (search) {
        _searchStatus = status;
      } else {
        _crawlStatus = status;
      }
    });
  }

  @override
  void dispose() {
    _testSignal?.stop();
    _search.dispose();
    _crawl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PageTitle(
        'Web settings',
        'Connect your own search and page-reading services, or use the built-in web tools.',
      ),
      const SizedBox(height: 18),
      if (Platform.isWindows) ...[
        Panel(
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('JavaScript for public browsing'),
            subtitle: const Text(
              'Run scripts on approved public pages so the agent can inspect and use controls such as tabs and load-more buttons.',
            ),
            value: _javascriptResearch,
            onChanged: _testSignal == null
                ? (value) => setState(() => _javascriptResearch = value)
                : null,
          ),
        ),
        const SizedBox(height: 12),
      ],
      _service(
        name: 'SearXNG',
        detail:
            'Sends public search terms to your instance. Enable JSON output in SearXNG.',
        controller: _search,
        example: 'http://127.0.0.1:8888',
        tokenVariable: 'XPOZIO_SEARXNG_TOKEN',
        status: _searchStatus,
        onTest: () => _test(search: true),
      ),
      const SizedBox(height: 12),
      _service(
        name: 'Crawl4AI',
        detail:
            'Extracts text from public pages. This service receives public URLs for extraction.',
        controller: _crawl,
        example: 'http://127.0.0.1:11235',
        tokenVariable: 'XPOZIO_CRAWL4AI_TOKEN',
        status: _crawlStatus,
        onTest: () => _test(search: false),
      ),
      const SizedBox(height: 14),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton(
          onPressed: _testSignal == null ? _save : null,
          child: const Text('Save web settings'),
        ),
      ),
    ],
  );

  Widget _service({
    required String name,
    required String detail,
    required TextEditingController controller,
    required String example,
    required String tokenVariable,
    required String? status,
    required VoidCallback onTest,
  }) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(detail, style: TextStyle(color: context.palette.muted)),
        const SizedBox(height: 12),
        TextField(
          controller: controller,
          enabled: _testSignal == null,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: '$name URL',
            hintText: example,
          ),
        ),
        const SizedBox(height: 8),
        SelectableText(
          Platform.environment[tokenVariable]?.isNotEmpty == true
              ? 'Bearer token loaded from $tokenVariable.'
              : 'If your server requires a bearer token, set $tokenVariable before launching Xpozio.',
          style: TextStyle(color: context.palette.muted),
        ),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: _testSignal == null ? onTest : null,
          child: Text('Test $name'),
        ),
        if (status != null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(status)),
      ],
    ),
  );
}
