import 'dart:convert';
import 'dart:io';

import 'process_exchange.dart';
import 'transport.dart';
import 'types.dart';

const sandboxImage = 'docker.io/library/python:3.13-alpine';

class CodeSandbox {
  static const _endpoint = 'npipe:////./pipe/dockerDesktopLinuxEngine';

  static File get _docker {
    final programFiles =
        Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    final file = File('$programFiles/Docker/Docker/resources/bin/docker.exe');
    if (!Platform.isWindows || !file.existsSync()) {
      throw const FormatException(
        'Install Docker Desktop with the Linux engine to use the Python sandbox.',
      );
    }
    return file;
  }

  Future<({int status, String output, String errors})> _command(
    List<String> args,
    StopSignal signal,
    Duration timeout, {
    List<int>? input,
  }) async {
    final result = await exchangeProcess(
      _docker.path,
      ['--host', _endpoint, ...args],
      signal: signal,
      timeout: timeout,
      input: input,
      environment: {
        for (final key in [
          'SystemRoot',
          'WINDIR',
          'USERPROFILE',
          'APPDATA',
          'LOCALAPPDATA',
          'TEMP',
          'TMP',
        ])
          key: ?Platform.environment[key],
      },
    );
    return (
      status: result.status,
      output: utf8.decode(result.stdout, allowMalformed: true),
      errors: utf8.decode(result.stderr, allowMalformed: true),
    );
  }

  Future<String> imageId(StopSignal signal) async {
    final engine = await _command(
      ['info', '--format', '{{.OSType}}'],
      signal,
      const Duration(seconds: 8),
    );
    if (engine.status != 0 || engine.output.trim() != 'linux') {
      throw const RequestFailure(
        'Start Docker Desktop with its local Linux engine.',
      );
    }
    final image = await _command(
      [
        'image',
        'inspect',
        '--format',
        '{{.Id}} {{json .RepoDigests}}',
        sandboxImage,
      ],
      signal,
      const Duration(seconds: 8),
    );
    final identity = RegExp(
      r'^(sha256:[0-9a-f]{64})\s+(.+)$',
    ).firstMatch(image.output.trim());
    final digests = identity == null ? null : jsonDecode(identity[2]!);
    if (image.status != 0 ||
        identity == null ||
        digests is! List ||
        !digests.whereType<String>().any(
          (digest) => RegExp(
            r'^(?:docker\.io/library/|library/)?python@sha256:[0-9a-f]{64}$',
          ).hasMatch(digest),
        )) {
      throw const RequestFailure(
        'The official Python image is missing. Pull docker.io/library/python:3.13-alpine in Docker Desktop.',
      );
    }
    return identity[1]!;
  }

  Future<({int status, String output, String errors})> run(
    String source,
    StopSignal signal,
  ) async {
    final input = utf8.encode(source);
    if (source.trim().isEmpty ||
        input.length > 32000 ||
        source.contains('\u0000')) {
      throw const FormatException(
        'Provide a Python script with 1 to 32,000 UTF-8 bytes.',
      );
    }
    final image = await imageId(signal);
    final name = 'xpozio-${makeId()}';
    final identity = ['--name', name, '--label', 'app=xpozio-sandbox'];
    try {
      final created = await _command(
        [
          'create',
          ...identity,
          '--interactive',
          '--pull',
          'never',
          '--network',
          'none',
          '--read-only',
          '--cap-drop',
          'ALL',
          '--security-opt',
          'no-new-privileges=true',
          '--user',
          '65534:65534',
          '--pids-limit',
          '32',
          '--cpus',
          '1',
          '--memory',
          '128m',
          '--memory-swap',
          '128m',
          '--restart',
          'no',
          '--no-healthcheck',
          '--tmpfs',
          '/tmp:rw,noexec,nosuid,nodev,size=16m,mode=1777',
          '--ulimit',
          'fsize=16777216:16777216',
          '--ulimit',
          'nofile=64:64',
          '--ulimit',
          'core=0:0',
          '--log-driver',
          'none',
          '--entrypoint',
          '/usr/bin/timeout',
          image,
          '-s',
          'KILL',
          '20',
          '/usr/local/bin/python',
          '-I',
          '-B',
          '-',
        ],
        signal,
        const Duration(seconds: 12),
      );
      if (created.status != 0) {
        throw RequestFailure(
          'Docker could not create the isolated run. ${clip(created.errors.trim(), 500)}',
        );
      }
      return await _command(
        ['start', '--attach', '--interactive', name],
        signal,
        const Duration(seconds: 27),
        input: input,
      );
    } finally {
      try {
        await _command(
          ['rm', '--force', '--volumes', name],
          StopSignal(),
          const Duration(seconds: 8),
        );
      } on IOException {
        // The fixed guest timeout also ends the job if Docker becomes unreachable.
      } on RequestFailure {
        // The fixed guest timeout also ends the job if Docker becomes unreachable.
      }
    }
  }
}
