import 'dart:convert';
import 'dart:io';

import 'transport.dart';
import 'types.dart';

class ModelInfo {
  const ModelInfo({
    required this.id,
    this.bytes,
    this.context,
    this.parameters,
    this.quantization,
    this.capabilities = const {},
  });

  final String id;
  final int? bytes;
  final int? context;
  final String? parameters;
  final String? quantization;
  final Set<String> capabilities;

  bool get supportsChat =>
      capabilities.contains('completion') ||
      (capabilities.isEmpty && !_nonChat.hasMatch(id));

  static final _nonChat = RegExp(
    r'embed|whisper|tts|imagegen|moderation|transcrib',
    caseSensitive: false,
  );
}

class ModelReply {
  const ModelReply(
    this.output,
    this.elapsed,
    this.tokens, {
    this.truncated = false,
  });
  final String output;
  final Duration elapsed;
  final int? tokens;
  final bool truncated;
}

abstract interface class ModelProvider {
  Future<List<ModelInfo>> discover({StopSignal? signal});

  Future<ModelReply> decide({
    required ModelInfo model,
    required String system,
    required String input,
    required Json schema,
    required StopSignal signal,
    int maxOutputTokens = 3500,
    void Function(String)? onOutput,
  });
}

ModelProvider providerFor(ProviderConfig config) => switch (config.kind) {
  ProviderKind.ollama => OllamaProvider(config),
  ProviderKind.compatible => CompatibleProvider(config),
  ProviderKind.anthropic => AnthropicProvider(config),
  ProviderKind.gemini => GeminiProvider(config),
};

class _Api {
  _Api(this.config);
  final ProviderConfig config;

  Future<Json> send(
    String path, {
    Json? data,
    Map<String, String>? query,
    StopSignal? signal,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final packet = await _request(
      path,
      data: data,
      query: query,
      signal: signal,
      timeout: timeout,
    );
    return object(jsonDecode(utf8.decode(packet.body)));
  }

  Future<Json?> events(
    String path,
    Json data,
    StopSignal signal,
    void Function(Json) onEvent, {
    Map<String, String>? query,
  }) async {
    Json? reply;
    await _request(
      path,
      data: data,
      query: query,
      signal: signal,
      timeout: const Duration(seconds: 120),
      accept: 'text/event-stream',
      consume: (body, type) async {
        if (type?.mimeType != 'text/event-stream') {
          reply = object(jsonDecode(await utf8.decoder.bind(body).join()));
          return;
        }
        final payload = <String>[];
        await for (final line
            in utf8.decoder.bind(body).transform(const LineSplitter())) {
          if (line.isEmpty && payload.isNotEmpty) {
            final text = payload.join('\n');
            payload.clear();
            if (text == '[DONE]') return;
            onEvent(object(jsonDecode(text)));
          } else if (line.startsWith('data:')) {
            payload.add(line.substring(line.startsWith('data: ') ? 6 : 5));
          }
        }
      },
    );
    return reply;
  }

  Future<Packet> _request(
    String path, {
    Json? data,
    Map<String, String>? query,
    StopSignal? signal,
    required Duration timeout,
    String accept = 'application/json',
    Future<void> Function(Stream<List<int>>, ContentType?)? consume,
  }) {
    final base = config.base;
    final keyVariable =
        config.kind.keyVariable ?? (config.useApiKey ? 'XPOZIO_API_KEY' : null);
    final key = keyVariable == null
        ? null
        : Platform.environment[keyVariable]?.trim();
    if (keyVariable != null && (key == null || key.isEmpty)) {
      throw RequestFailure(
        'Set $keyVariable in the app environment and relaunch.',
      );
    }
    return request(
      base.replace(path: '${base.path}$path', queryParameters: query),
      body: data,
      token: config.kind == ProviderKind.compatible ? key : null,
      headers: switch (config.kind) {
        ProviderKind.anthropic => {
          'x-api-key': key!,
          'anthropic-version': '2023-06-01',
        },
        ProviderKind.gemini => {'x-goog-api-key': key!},
        _ => const {},
      },
      signal: signal,
      timeout: timeout,
      maxBytes: 1024 * 1024,
      accept: accept,
      consume: consume,
    );
  }
}

class OllamaProvider implements ModelProvider {
  OllamaProvider(this.config, {this.disableThinking = false})
    : _api = _Api(config);

  final ProviderConfig config;
  final bool disableThinking;
  final _Api _api;

  int contextFor(ModelInfo model) {
    final requested = config.requestedContextFor(model.id);
    final limit = model.context;
    return limit != null && limit > 0 && limit < requested ? limit : requested;
  }

  Future<Set<String>> capabilities(String id, StopSignal signal) async {
    final reply = await _api.send(
      '/api/show',
      data: {'model': id},
      signal: signal,
    );
    return (reply['capabilities'] as List? ?? const [])
        .whereType<String>()
        .toSet();
  }

  @override
  Future<List<ModelInfo>> discover({StopSignal? signal}) async {
    final data = await _api.send('/api/tags', signal: signal);
    final items = data['models'] as List? ?? const [];
    final candidates = items
        .map(object)
        .where((item) => item['name'] is String);
    return candidates.map((item) {
      final details = item['details'] is Map<String, Object?>
          ? object(item['details'])
          : <String, Object?>{};
      return ModelInfo(
        id: item['name'] as String,
        bytes: details['size'] as int? ?? item['size'] as int?,
        context: details['context_length'] as int?,
        parameters: details['parameter_size'] as String?,
        quantization: details['quantization_level'] as String?,
        capabilities:
            (item['capabilities'] as List? ??
                    (const {
                          'bert',
                          'nomic-bert',
                          'snowflake-arctic',
                        }.contains(details['family'])
                        ? const ['embedding']
                        : const []))
                .whereType<String>()
                .toSet(),
      );
    }).toList();
  }

  @override
  Future<ModelReply> decide({
    required ModelInfo model,
    required String system,
    required String input,
    required Json schema,
    required StopSignal signal,
    int maxOutputTokens = 3500,
    String? imageBase64,
    void Function(String)? onOutput,
  }) async {
    final watch = Stopwatch()..start();
    final base = config.base;
    final output = StringBuffer();
    int? tokens;
    var finished = false;
    var truncated = false;
    await request(
      base.replace(path: '${base.path}/api/chat'),
      body: {
        'model': model.id,
        'stream': true,
        'format': schema,
        'keep_alive': '5m',
        if (disableThinking || model.capabilities.contains('thinking'))
          'think': false,
        'options': {
          'temperature': 0.15,
          'num_ctx': contextFor(model),
          'num_predict': maxOutputTokens,
        },
        'messages': [
          {'role': 'system', 'content': system},
          {
            'role': 'user',
            'content': input,
            if (imageBase64 != null) 'images': [imageBase64],
          },
        ],
      },
      signal: signal,
      accept: 'application/x-ndjson',
      timeout: const Duration(minutes: 5),
      headerTimeout: const Duration(seconds: 125),
      idleTimeout: const Duration(seconds: 90),
      maxBytes: 2 * 1024 * 1024,
      consume: (body, _) async {
        await for (final line
            in utf8.decoder.bind(body).transform(const LineSplitter())) {
          if (line.trim().isEmpty) continue;
          final data = object(jsonDecode(line));
          if (data['error'] is String) {
            throw const RequestFailure('Ollama reported an inference error.');
          }
          if (data['message'] case {
            'content': final String text,
          } when text.isNotEmpty) {
            output.write(text);
            onOutput?.call(text);
          }
          if (data['done'] == true) {
            finished = true;
            tokens = data['eval_count'] as int?;
            truncated = data['done_reason'] == 'length';
            return;
          }
        }
      },
    );
    if (!finished) {
      throw const RequestFailure(
        'The Ollama response ended before completion.',
      );
    }
    return ModelReply(
      output.toString(),
      watch.elapsed,
      tokens,
      truncated: truncated,
    );
  }
}

class CompatibleProvider implements ModelProvider {
  CompatibleProvider(ProviderConfig config) : _api = _Api(config);
  final _Api _api;
  bool _jsonMode = true;
  bool _streaming = true;

  @override
  Future<List<ModelInfo>> discover({StopSignal? signal}) async {
    final data = await _api.send('/models', signal: signal);
    return (data['data'] as List? ?? const [])
        .map(object)
        .map((entry) => entry['id'])
        .whereType<String>()
        .map((id) => ModelInfo(id: id))
        .toList();
  }

  @override
  Future<ModelReply> decide({
    required ModelInfo model,
    required String system,
    required String input,
    required Json schema,
    required StopSignal signal,
    int maxOutputTokens = 3500,
    void Function(String)? onOutput,
  }) async {
    final watch = Stopwatch()..start();
    Future<ModelReply> send({required bool streaming}) async {
      final data = {
        'model': model.id,
        'stream': streaming,
        if (_jsonMode) 'response_format': {'type': 'json_object'},
        'messages': [
          {
            'role': 'system',
            'content': '$system\nJSON action schema: ${jsonEncode(schema)}',
          },
          {'role': 'user', 'content': input},
        ],
      };
      const path = '/chat/completions';
      if (!streaming) {
        return _reply(
          await _api.send(
            path,
            data: data,
            signal: signal,
            timeout: const Duration(seconds: 120),
          ),
          watch.elapsed,
        );
      }
      final output = StringBuffer();
      String? reason;
      int? tokens;
      final buffered = await _api.events(path, data, signal, (event) {
        if (event['error'] != null) {
          throw const RequestFailure(
            'The chat provider reported an inference error.',
          );
        }
        if (event['usage'] case {'completion_tokens': final int count}) {
          tokens = count;
        }
        if (event['choices'] case [final Json choice, ...]) {
          if (choice['delta'] case {
            'content': final String text,
          } when text.isNotEmpty) {
            output.write(text);
            onOutput?.call(text);
          }
          reason ??= choice['finish_reason'] as String?;
        }
      });
      if (buffered != null) return _reply(buffered, watch.elapsed);
      if (reason == null) {
        throw const RequestFailure(
          'The chat response ended before completion.',
        );
      }
      return ModelReply(
        output.toString(),
        watch.elapsed,
        tokens,
        truncated: reason == 'length',
      );
    }

    final streaming = _streaming && onOutput != null;
    Future<ModelReply> withJsonFallback(bool streaming) async {
      try {
        return await send(streaming: streaming);
      } on RequestFailure catch (failure) {
        if (!_jsonMode || !const {400, 422}.contains(failure.status)) rethrow;
        _jsonMode = false;
        return send(streaming: streaming);
      }
    }

    try {
      return await withJsonFallback(streaming);
    } on RequestFailure catch (failure) {
      if (!streaming || !const {400, 422, 501}.contains(failure.status)) {
        rethrow;
      }
      _streaming = false;
      return withJsonFallback(false);
    }
  }

  ModelReply _reply(Json data, Duration elapsed) {
    final choices = data['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const FormatException('The provider returned no chat completion.');
    }
    final option = object(choices.first);
    final message = object(option['message']);
    final usage = data['usage'];
    return ModelReply(
      message['content'] as String? ?? '',
      elapsed,
      usage is Map ? usage['completion_tokens'] as int? : null,
      truncated: option['finish_reason'] == 'length',
    );
  }
}

class AnthropicProvider implements ModelProvider {
  AnthropicProvider(ProviderConfig config) : _api = _Api(config);
  final _Api _api;

  @override
  Future<List<ModelInfo>> discover({StopSignal? signal}) async {
    final response = await _api.send(
      '/models',
      query: {'limit': '100'},
      signal: signal,
    );
    return (response['data'] as List? ?? const [])
        .map(object)
        .where((entry) => entry['id'] is String)
        .map((entry) => ModelInfo(id: entry['id'] as String))
        .toList();
  }

  @override
  Future<ModelReply> decide({
    required ModelInfo model,
    required String system,
    required String input,
    required Json schema,
    required StopSignal signal,
    int maxOutputTokens = 3500,
    void Function(String)? onOutput,
  }) async {
    final clock = Stopwatch()..start();
    const path = '/messages';
    final data = {
      'model': model.id,
      'max_tokens': maxOutputTokens,
      if (onOutput != null) 'stream': true,
      'system':
          '$system\nReturn only JSON matching this schema: ${jsonEncode(schema)}',
      'messages': [
        {'role': 'user', 'content': input},
      ],
    };
    final Json response;
    if (onOutput != null) {
      final output = StringBuffer();
      var finished = false;
      String? reason;
      int? tokens;
      final buffered = await _api.events(path, data, signal, (event) {
        switch (event['type']) {
          case 'content_block_start' || 'content_block_delta':
            final block = event['delta'] ?? event['content_block'];
            if (block case {
              'type': 'text' || 'text_delta',
              'text': final String text,
            } when text.isNotEmpty) {
              output.write(text);
              onOutput(text);
            }
          case 'message_delta':
            if (event['delta'] case {'stop_reason': final String value}) {
              reason = value;
            }
            if (event['usage'] case {'output_tokens': final int count}) {
              tokens = count;
            }
          case 'message_stop':
            finished = true;
          case 'error':
            throw const RequestFailure(
              'The Anthropic provider reported an inference error.',
            );
        }
      });
      if (buffered == null) {
        if (!finished) {
          throw const RequestFailure(
            'The Anthropic response ended before completion.',
          );
        }
        return ModelReply(
          output.toString(),
          clock.elapsed,
          tokens,
          truncated: reason == 'max_tokens',
        );
      }
      response = buffered;
    } else {
      response = await _api.send(
        path,
        data: data,
        signal: signal,
        timeout: const Duration(seconds: 120),
      );
    }
    final usage = response['usage'];
    return ModelReply(
      _textParts(response['content'], (entry) => entry['type'] == 'text'),
      clock.elapsed,
      usage is Map ? usage['output_tokens'] as int? : null,
      truncated: response['stop_reason'] == 'max_tokens',
    );
  }
}

class GeminiProvider implements ModelProvider {
  GeminiProvider(ProviderConfig config) : _api = _Api(config);
  final _Api _api;

  @override
  Future<List<ModelInfo>> discover({StopSignal? signal}) async {
    final response = await _api.send(
      '/models',
      query: {'pageSize': '100'},
      signal: signal,
    );
    return (response['models'] as List? ?? const [])
        .map(object)
        .where(
          (entry) =>
              entry['name'] is String &&
              (entry['supportedGenerationMethods'] as List? ?? const [])
                  .contains('generateContent'),
        )
        .map(
          (entry) => ModelInfo(
            id: (entry['name'] as String).replaceFirst(RegExp(r'^models/'), ''),
            context: entry['inputTokenLimit'] as int?,
            capabilities: const {'completion'},
          ),
        )
        .toList();
  }

  @override
  Future<ModelReply> decide({
    required ModelInfo model,
    required String system,
    required String input,
    required Json schema,
    required StopSignal signal,
    int maxOutputTokens = 3500,
    void Function(String)? onOutput,
  }) async {
    final id = model.id.replaceFirst(RegExp(r'^models/'), '');
    if (!RegExp(r'^[A-Za-z0-9._-]{1,160}$').hasMatch(id)) {
      throw const FormatException('Enter a valid Gemini model ID.');
    }
    final clock = Stopwatch()..start();
    final data = {
      'systemInstruction': {
        'parts': [
          {
            'text':
                '$system\nReturn only JSON matching this schema: ${jsonEncode(schema)}',
          },
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': input},
          ],
        },
      ],
      'generationConfig': {
        'maxOutputTokens': maxOutputTokens,
        'responseMimeType': 'application/json',
      },
    };
    final Json response;
    if (onOutput != null) {
      final output = StringBuffer();
      String? reason;
      int? tokens;
      final buffered = await _api.events(
        '/models/$id:streamGenerateContent',
        data,
        signal,
        (event) {
          if (event['error'] != null) {
            throw const RequestFailure('Gemini reported an inference error.');
          }
          if (event['usageMetadata'] case {
            'candidatesTokenCount': final int count,
          }) {
            tokens = count;
          }
          if (event['candidates'] case [final Json candidate, ...]) {
            if (candidate['content'] case {'parts': final List parts}) {
              final text = _textParts(
                parts,
                (entry) => entry['thought'] != true,
              );
              if (text.isNotEmpty) {
                output.write(text);
                onOutput(text);
              }
            }
            reason ??= candidate['finishReason'] as String?;
          }
        },
        query: {'alt': 'sse'},
      );
      if (buffered == null) {
        if (reason == null) {
          throw const RequestFailure(
            'The Gemini response ended before completion.',
          );
        }
        return ModelReply(
          output.toString(),
          clock.elapsed,
          tokens,
          truncated: reason == 'MAX_TOKENS',
        );
      }
      response = buffered;
    } else {
      response = await _api.send(
        '/models/$id:generateContent',
        data: data,
        signal: signal,
        timeout: const Duration(seconds: 120),
      );
    }
    final candidates = response['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw const FormatException('Gemini returned no completion.');
    }
    final candidate = object(candidates.first);
    final content = object(candidate['content']);
    final usage = response['usageMetadata'];
    return ModelReply(
      _textParts(content['parts'], (entry) => entry['thought'] != true),
      clock.elapsed,
      usage is Map ? usage['candidatesTokenCount'] as int? : null,
      truncated: candidate['finishReason'] == 'MAX_TOKENS',
    );
  }
}

String _textParts(Object? value, bool Function(Json) include) =>
    (value as List? ?? const [])
        .map(object)
        .where(include)
        .map((part) => part['text'])
        .whereType<String>()
        .join();

class ModelRouter {
  final Map<String, double> _timePerToken = {};

  void observe(String id, ModelReply reply) {
    final count = reply.tokens;
    if (count == null || count < 1) return;
    final sample = reply.elapsed.inMilliseconds / count;
    _timePerToken.update(
      id,
      (old) => old * 0.75 + sample * 0.25,
      ifAbsent: () => sample,
    );
  }

  List<ModelInfo> route(
    ProviderConfig config,
    List<ModelInfo> discovered, {
    int? availableBytes,
    bool includeFallbacks = false,
  }) {
    ModelInfo? selected;
    if (config.model.isNotEmpty) {
      selected =
          discovered.where((model) => model.id == config.model).firstOrNull ??
          ModelInfo(id: config.model);
      if (selected.capabilities.contains('embedding') &&
          !selected.capabilities.contains('completion')) {
        throw const FormatException(
          'Select a chat model for objectives. Embedding models are used for memory search.',
        );
      }
      if (!includeFallbacks) return [selected];
    }
    final usable = discovered
        .where((model) => model.id != selected?.id && model.supportsChat)
        .toList();
    if (config.kind != ProviderKind.ollama) {
      if (selected == null) {
        throw const FormatException('Choose a chat model for this provider.');
      }
      return [selected, ...usable.take(2)];
    }
    const gb = 1024 * 1024 * 1024;
    final ceiling = availableBytes == null
        ? 10 * gb
        : (availableBytes * 0.72).round();
    final candidates = usable
        .where((model) => model.bytes == null || model.bytes! <= ceiling)
        .toList();
    final suitable = candidates.isNotEmpty ? candidates : usable;
    double score(ModelInfo model) {
      final size = (model.bytes ?? 4 * gb) / gb;
      final latency = _timePerToken[model.id] ?? 30;
      final toolBonus = model.capabilities.contains('tools') ? 1.7 : 0;
      return switch (config.profile) {
        Profile.lightweight => -size - latency / 180 + toolBonus * 0.4,
        Profile.balanced => -(size - 3.5).abs() - latency / 220 + toolBonus,
        Profile.deep => size * 0.7 - latency / 220 + toolBonus,
      };
    }

    suitable.sort((a, b) => score(b).compareTo(score(a)));
    if (selected != null) return [selected, ...suitable.take(2)];
    if (suitable.length < 2 || config.profile == Profile.deep) return suitable;
    final first = suitable.first;
    final stronger = suitable
        .skip(1)
        .where(
          (model) =>
              (model.bytes ?? 0) > (first.bytes ?? 0) &&
              model.capabilities.contains('tools'),
        );
    return [
      first,
      if (stronger.isNotEmpty) stronger.first,
      ...suitable.skip(1).where((m) => stronger.firstOrNull != m),
    ];
  }
}
