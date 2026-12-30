import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'transport.dart';

Future<({int status, Uint8List stdout, Uint8List stderr})> exchangeProcess(
  String executable,
  List<String> arguments, {
  required StopSignal signal,
  required Duration timeout,
  int maxOutput = 128 * 1024,
  List<int>? input,
  Map<String, String>? environment,
}) async {
  signal.check();
  final process = await Process.start(
    executable,
    arguments,
    environment: environment,
    includeParentEnvironment: environment == null,
  );
  var exceeded = false;
  var total = 0;
  final out = BytesBuilder(copy: false);
  final err = BytesBuilder(copy: false);
  void add(BytesBuilder target, List<int> bytes) {
    total += bytes.length;
    if (total > maxOutput) {
      if (!exceeded) process.kill();
      exceeded = true;
      return;
    }
    target.add(bytes);
  }

  void Function()? detach;
  try {
    detach = signal.listen(() => process.kill());
    var status = -1;
    await Future.wait<void>([
      process.exitCode.then<void>((value) => status = value),
      process.stdout.forEach((bytes) => add(out, bytes)),
      process.stderr.forEach((bytes) => add(err, bytes)),
      () async {
        try {
          if (input != null) process.stdin.add(input);
          await process.stdin.close();
        } on IOException {
          // The worker's exit code and stderr report startup or input failures.
        }
      }(),
    ]).timeout(timeout);
    signal.check();
    if (exceeded) {
      throw const RequestFailure('The operation exceeded its output limit.');
    }
    return (status: status, stdout: out.takeBytes(), stderr: err.takeBytes());
  } on TimeoutException {
    signal.check();
    throw const RequestFailure('The operation exceeded its time limit.');
  } finally {
    detach?.call();
    process.kill();
  }
}
