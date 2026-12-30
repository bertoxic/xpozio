import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'sources.dart';
import 'transport.dart';
import 'types.dart';

class RepositorySnapshot {
  const RepositorySnapshot(this.source, this.paths);

  final SourceInput source;
  final List<String> paths;
}

Future<RepositorySnapshot> captureRepository(
  String directory,
  StopSignal signal,
) async {
  final root = await Directory(directory).resolveSymbolicLinks();
  final separator = Platform.pathSeparator;
  final prefix = root.endsWith(separator) ? root : '$root$separator';
  final base = Platform.isWindows ? prefix.toLowerCase() : prefix;
  if (FileSystemEntity.parentOf(root) == root) {
    throw const FormatException('Choose a project folder inside the drive.');
  }
  const skipDirectories = {
    'node_modules',
    'vendor',
    'build',
    'dist',
    'target',
    '__pycache__',
    'coverage',
    'packages',
    'bin',
    'obj',
  };
  const names = {
    'dockerfile',
    'makefile',
    'readme',
    'license',
    'cmakelists.txt',
  };
  const extraExtensions = {
    'go',
    'rs',
    'swift',
    'kt',
    'java',
    'toml',
    'tsx',
    'jsx',
    'cs',
    'hpp',
    'cc',
    'cpp',
    'sh',
    'ps1',
  };
  final paths = <String>[];
  final excerpts = <String>[];
  final folders = [(Directory(root), 0)];
  final visited = {Platform.isWindows ? root.toLowerCase() : root};
  var inspected = 0;
  var characters = 0;
  for (var index = 0; index < folders.length && inspected < 1000; index++) {
    final (folder, depth) = folders[index];
    final entries = await folder
        .list(followLinks: false)
        .take(1000 - inspected)
        .toList();
    inspected += entries.length;
    final sorted = entries..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in sorted) {
      signal.check();
      final name = entry.path.split(separator).last.toLowerCase();
      if (name.startsWith('.') ||
          name == 'package-lock.json' ||
          RegExp(
            r'(^|[_.-])(secrets?|credentials?|private[-_]?key)([_.-]|$)',
          ).hasMatch(name)) {
        continue;
      }
      if (entry is Directory) {
        if (depth < 5 && !skipDirectories.contains(name)) {
          try {
            final resolved = await entry.resolveSymbolicLinks();
            final key = Platform.isWindows ? resolved.toLowerCase() : resolved;
            if (_inside(resolved, base) && visited.add(key)) {
              folders.add((Directory(resolved), depth + 1));
            }
          } on FileSystemException {
            signal.check();
          }
        }
        continue;
      }
      if (entry is! File ||
          (!names.contains(name) &&
              !sourceExtensions.contains(name.split('.').last) &&
              !extraExtensions.contains(name.split('.').last))) {
        continue;
      }
      try {
        final resolved = await entry.resolveSymbolicLinks();
        if (!_inside(resolved, base)) continue;
        final relative = resolved
            .substring(prefix.length)
            .replaceAll(separator, '/');
        if (paths.contains(relative)) continue;
        paths.add(relative);
        if (excerpts.length >= 24 || characters >= 72000) continue;
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in File(resolved).openRead(0, 6000)) {
          signal.check();
          bytes.add(chunk);
        }
        final raw = utf8.decode(bytes.takeBytes(), allowMalformed: true);
        if (raw.trim().isEmpty || raw.contains('\u0000')) continue;
        final text = clip(redact(raw), 3000);
        excerpts.add('FILE $relative\n$text');
        characters += text.length;
      } on FileSystemException {
        signal.check();
      }
    }
  }
  if (excerpts.isEmpty) {
    throw const FormatException(
      'No readable code or text files were found in that project folder.',
    );
  }
  final name = root.split(separator).last;
  return RepositorySnapshot(
    SourceInput(
      'Repository · $name',
      'Project folder snapshot',
      'file',
      'Repository $name\nPaths in the bounded scan\n${clip(paths.join('\n'), 24000)}\n\n'
          'File excerpts\n\n${excerpts.join('\n\n')}',
    ),
    List.unmodifiable(paths),
  );
}

bool _inside(String path, String rootPrefix) =>
    (Platform.isWindows ? path.toLowerCase() : path).startsWith(rootPrefix);
