import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'store.dart';
import 'transport.dart';
import 'types.dart';

class MemoryNote {
  MemoryNote(Json row)
    : id = row['id'] as String,
      title = row['title'] as String,
      content = row['content'] as String,
      origin = row['origin'] as String,
      updated = row['updated'] as int,
      embedding = row['embedding'] as Uint8List?;
  final String id, title, content, origin;
  final int updated;
  final Uint8List? embedding;
}

class MemoryLibrary {
  MemoryLibrary(this.store, this.provider);
  final Store store;
  final ProviderConfig provider;
  static const model = 'all-minilm:22m';

  List<MemoryNote> get entries => store.memories().map(MemoryNote.new).toList();

  Future<Uint8List> _encode(List<String> pieces, StopSignal signal) async {
    final base = provider.kind == ProviderKind.ollama && provider.local
        ? provider.base
        : const ProviderConfig().base;
    final reply = await request(
      base.replace(path: '${base.path}/api/embed'),
      body: {'model': model, 'input': pieces, 'keep_alive': '2m'},
      signal: signal,
      timeout: const Duration(seconds: 35),
      maxBytes: 4 * 1024 * 1024,
    );
    final embeddings = object(
      jsonDecode(utf8.decode(reply.body)),
    )['embeddings'];
    if (embeddings is! List || embeddings.length != pieces.length) {
      throw const FormatException('Ollama returned an invalid embedding.');
    }
    final values = Float64List(384);
    for (final vector in embeddings) {
      if (vector is! List || vector.length != values.length) {
        throw const FormatException(
          'Ollama returned an unexpected embedding dimension.',
        );
      }
      for (var index = 0; index < vector.length; index++) {
        final value = vector[index];
        if (value is! num || !value.isFinite) {
          throw const FormatException(
            'Ollama returned an invalid embedding value.',
          );
        }
        values[index] += value.toDouble();
      }
    }
    final norm = math.sqrt(
      values.fold<double>(0, (sum, value) => sum + value * value),
    );
    if (norm <= 0) {
      throw const FormatException('Ollama returned an empty embedding.');
    }
    final out = Float32List(values.length);
    for (var i = 0; i < out.length; i++) {
      out[i] = values[i] / norm;
    }
    return out.buffer.asUint8List();
  }

  Future<void> index(MemoryNote note, StopSignal signal) async {
    final text = note.content.runes.toList();
    final parts = [
      for (var offset = 0; offset < text.length; offset += 800)
        '${note.title}\n${String.fromCharCodes(text.sublist(offset, math.min(offset + 800, text.length)))}',
    ];
    final vector = await _encode(parts, signal);
    signal.check();
    store.storeMemoryEmbedding(note.id, note.updated, vector);
  }

  Future<({List<MemoryNote> notes, bool semantic})> recall(
    String query,
    StopSignal signal, {
    int limit = 10,
  }) async {
    final notes = entries;
    if (query.trim().isEmpty) {
      return (notes: notes.take(limit).toList(), semantic: false);
    }
    Uint8List? encoded;
    if (notes.any((entry) => entry.embedding != null)) {
      try {
        encoded = await _encode([redact(clip(query, 1600))], signal);
      } on RequestFailure {
        signal.check();
      }
    }
    final vector = encoded?.buffer.asFloat32List();
    final keyword = _terms(query);
    final scored = <(MemoryNote, double)>[];
    for (final note in notes) {
      final targets = _terms('${note.title} ${note.content}');
      final overlap = keyword.isEmpty
          ? 0.0
          : targets.intersection(keyword).length / keyword.length;
      final stored = note.embedding;
      var similarity = 0.0;
      if (vector != null && stored?.length == vector.lengthInBytes) {
        final other = stored!.buffer.asFloat32List(
          stored.offsetInBytes,
          vector.length,
        );
        for (var i = 0; i < vector.length; i++) {
          similarity += vector[i] * other[i];
        }
      }
      if (overlap > 0 || similarity >= 0.28) {
        scored.add((note, 0.35 * overlap + similarity));
      }
    }
    scored.sort((a, b) {
      final score = b.$2.compareTo(a.$2);
      return score == 0 ? b.$1.updated.compareTo(a.$1.updated) : score;
    });
    return (
      notes: scored.take(limit).map((item) => item.$1).toList(),
      semantic: vector != null,
    );
  }

  String addToSources(MemoryNote note) => store.addSource(
    title: note.title,
    origin: 'Workspace memory · ${note.origin}',
    kind: 'memory',
    content: note.content,
  );
}

Set<String> _terms(String text) => RegExp(r'[\p{L}\p{N}]{3,}', unicode: true)
    .allMatches(text.toLowerCase())
    .map((match) => match[0]!)
    .where(
      (word) => !const {
        'the',
        'and',
        'for',
        'with',
        'what',
        'was',
        'from',
        'this',
        'who',
        'where',
      }.contains(word),
    )
    .toSet();
