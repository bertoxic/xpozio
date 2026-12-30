import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html;

import 'sources.dart';
import 'transport.dart';
import 'types.dart';

class BrowserPage {
  const BrowserPage(this.source, this.observation);

  final SourceInput source;
  final Json observation;
}

class PublicBrowser {
  Process? _process;
  StreamIterator<String>? _lines;
  Uri? _current;
  WebBrowser preferred = WebBrowser.system;
  bool javascript = false;

  Future<void> _open() async {
    if (!Platform.isWindows) {
      throw const FormatException('Browser sessions are bundled for Windows.');
    }
    final install = File(Platform.resolvedExecutable).parent.path;
    final script = File('$install/browser/render.cjs');
    final node = File(
      '${Platform.environment['ProgramFiles'] ?? r'C:\Program Files'}/nodejs/node.exe',
    );
    if (!script.existsSync() || !node.existsSync()) {
      throw const FormatException(
        'Browser sessions require the complete Xpozio release and Node.js 20 or newer.',
      );
    }
    final allowedEnvironment = {
      'SystemRoot',
      'ProgramFiles',
      'ProgramFiles(x86)',
      'TEMP',
      'TMP',
      'USERPROFILE',
      'LOCALAPPDATA',
    };
    final process = _process = await Process.start(
      node.path,
      [script.path, preferred.name, if (javascript) 'javascript'],
      includeParentEnvironment: false,
      environment: {
        for (final key in allowedEnvironment) key: ?Platform.environment[key],
      },
    );
    _lines = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    unawaited(process.stderr.drain<void>());
    unawaited(process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
  }

  Future<void> start() async {
    if (_process == null) await _open();
  }

  Future<Json> _exchange(Json command, StopSignal signal) async {
    signal.check();
    void Function()? detach;
    try {
      await start();
      final process = _process!;
      final lines = _lines!;
      detach = signal.listen(() => process.kill());
      signal.check();
      process.stdin.writeln(jsonEncode(command));
      final hasResult = await lines.moveNext().timeout(
        const Duration(seconds: 40),
      );
      signal.check();
      if (!hasResult) {
        await close();
        throw const FormatException(
          'The visible browser closed before rendering the page.',
        );
      }
      final view = object(jsonDecode(lines.current));
      if (view['error'] case final String error) throw FormatException(error);
      return view;
    } on TimeoutException {
      await close();
      signal.check();
      throw const FormatException('The browser renderer timed out.');
    } on ProcessException {
      await close();
      signal.check();
      throw const FormatException(
        'The browser renderer exited before returning a page.',
      );
    } finally {
      detach?.call();
    }
  }

  Future<void> showResults(
    SourceInput source,
    ResearchKind kind,
    StopSignal signal,
  ) async {
    final address = Uri.https(
      source.origin == 'DuckDuckGo web search'
          ? 'duckduckgo.com'
          : 'www.bing.com',
      kind == ResearchKind.news ? '/news/search' : '/',
    );
    const escape = HtmlEscape();
    final title = escape.convert(source.title);
    final text = escape.convert(clip(source.content, 42000));
    _current = null;
    await _exchange({
      'action': 'show',
      'url': address.toString(),
      'html':
          '<title>$title</title><main style="margin:48px auto;max-width:920px;'
          'padding:0 30px;color:#181725;font:16px/1.55 Segoe UI,sans-serif">'
          '<h1>$title</h1><pre style="white-space:pre-wrap;font:inherit">$text</pre></main>',
    }, signal);
  }

  Future<String> _document(Uri uri, StopSignal signal) async {
    final (body, isHtml) = await fetchPublicDocument(uri, signal);
    final document = isHtml
        ? html.parse(body)
        : html.parse(
            '<title></title><pre>${const HtmlEscape().convert(body)}</pre>',
          );
    for (final item in document.querySelectorAll(
      'base, meta[http-equiv], iframe, object, embed, svg a'
      '${javascript ? '' : ', script, form'}',
    )) {
      item.remove();
    }
    return document.outerHtml;
  }

  Future<BrowserPage> render(Uri uri, StopSignal signal, {int y = 0}) async {
    final view = await _exchange({
      'action': 'show',
      'url': uri.toString(),
      'html': await _document(uri, signal),
      'y': y,
    }, signal);
    return _renderedPage(uri, view);
  }

  Future<BrowserPage> follow(
    Uri from,
    Uri target,
    int y,
    StopSignal signal,
  ) async {
    if (_current != from) await render(from, signal, y: y);
    final view = await _exchange({
      'action': 'follow',
      'from': from.toString(),
      'url': target.toString(),
      'html': await _document(target, signal),
    }, signal);
    return _renderedPage(target, view);
  }

  Future<BrowserPage> interact(
    Uri uri,
    int y,
    Json arguments,
    StopSignal signal,
  ) async {
    if (_current != uri) await render(uri, signal, y: y);
    final view = await _exchange({
      'action': arguments['operation'],
      'from': uri.toString(),
      'text': arguments['text'],
      'element': arguments['element'],
      'label': arguments['label'],
    }, signal);
    return _renderedPage(uri, view);
  }

  BrowserPage _renderedPage(Uri uri, Json view) {
    final shown = publicAddress(view['url'] as String);
    if (shown.origin != uri.origin) {
      throw const FormatException(
        'The browser page moved outside the approved site.',
      );
    }
    _current = shown;
    final links = <Json>[];
    for (final item in (view['links'] as List? ?? const []).take(30)) {
      final link = object(item);
      final target = publicAddress(link['url'] as String);
      if (target.origin == uri.origin) {
        links.add({
          'id': links.length + 1,
          'label': redact(link['label'] as String),
          'url': target.toString(),
        });
      }
    }
    final title = (view['title'] as String).trim();
    final text = (view['text'] as String).trim();
    final viewport = object(view['viewport']);
    return BrowserPage(
      SourceInput(
        title.isEmpty ? uri.host : title,
        _publicOrigin(shown),
        'web',
        text.isEmpty
            ? 'No readable text was visible in the rendered page.'
            : text,
      ),
      {
        'url': shown.toString(),
        'links': links,
        'viewport': {
          'y': viewport['y'],
          'max_y': viewport['max_y'],
          'text': redact(viewport['text'] as String),
        },
        'details': [
          for (final item in (view['details'] as List).cast<Json>())
            {'id': item['id'], 'label': redact(item['label'] as String)},
        ],
        if (view['javascript'] == true) ...{
          'javascript': true,
          'revision': sha256
              .convert(utf8.encode(jsonEncode([text, view['controls']])))
              .toString(),
          'controls': [
            for (final item in (view['controls'] as List).cast<Json>())
              {
                'id': item['id'],
                'label': redact(item['label'] as String),
                'role': item['role'],
                'state': item['state'],
              },
          ],
        },
      },
    );
  }

  Future<BrowserPage> read(Uri uri, StopSignal signal) async {
    final (body, isHtml) = await fetchPublicDocument(uri, signal);
    if (!isHtml) {
      return BrowserPage(
        SourceInput(uri.host, _publicOrigin(uri), 'web', clip(body, 48000)),
        {'url': uri.toString(), 'links': const []},
      );
    }
    final doc = html.parse(body);
    for (final node in doc.querySelectorAll(
      'script, style, noscript, iframe, form, template, [hidden], [aria-hidden="true"]',
    )) {
      node.remove();
    }
    final links = <Json>[];
    final seen = <String>{uri.toString()};
    for (final anchor in doc.querySelectorAll('a[href]')) {
      final label = anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (label.isEmpty) continue;
      final target = uri
          .resolveUri(Uri.tryParse(anchor.attributes['href'] ?? '') ?? uri)
          .removeFragment();
      if (target.scheme != 'https' ||
          target.origin != uri.origin ||
          target.userInfo.isNotEmpty ||
          target.toString().length > 2048 ||
          !seen.add(target.toString())) {
        continue;
      }
      links.add({
        'id': links.length + 1,
        'label': redact(clip(label, 150)),
        'url': target.toString(),
      });
      if (links.length == 30) break;
    }
    final title = doc.querySelector('title')?.text.trim();
    final root = doc.querySelector('main, article, [role="main"]') ?? doc.body;
    final text = root?.text.trim() ?? '';
    return BrowserPage(
      SourceInput(
        title == null || title.isEmpty ? uri.host : clip(title, 180),
        _publicOrigin(uri),
        'web',
        clip(text.isEmpty ? 'No readable text was found.' : text, 48000),
      ),
      {'url': uri.toString(), 'links': links},
    );
  }

  Future<void> close() async {
    final process = _process;
    final lines = _lines;
    _process = null;
    _lines = null;
    _current = null;
    if (process == null) return;
    try {
      await process.stdin.close().timeout(const Duration(seconds: 2));
      await process.exitCode.timeout(const Duration(seconds: 4));
    } catch (_) {
      process.kill();
    } finally {
      await lines?.cancel();
    }
  }
}

String _publicOrigin(Uri uri) =>
    Uri(scheme: 'https', host: uri.host, path: uri.path).toString();
