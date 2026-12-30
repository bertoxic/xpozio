import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sources.dart';
import 'transport.dart';
import 'types.dart';

Future<(SourceInput, String)> writeNotepadDraft(
  Directory workspace,
  String runId,
  Json arguments,
  StopSignal signal,
) async {
  final content = redact(
    requiredText(arguments, 'text', max: 8000, multiline: true),
  );
  final title = redact(requiredText(arguments, 'title', max: 100));
  final install = File(Platform.resolvedExecutable).parent.path;
  final worker = File('$install/xpozio_notepad.exe');
  if (!worker.existsSync()) {
    throw const FormatException(
      'Microsoft Notepad requires the complete Xpozio Windows release.',
    );
  }
  final marker = 'Xpozio-$runId';
  final folder = Directory('${workspace.path}/notepad');
  await folder.create(recursive: true);
  final opened = File('${folder.path}/$marker.txt').absolute;
  final saved = File('${folder.path}/$marker-draft.txt').absolute;
  final source = SourceInput(title, 'Microsoft Notepad', 'desktop', content);
  if (await saved.exists()) {
    if (await saved.readAsString() != content) {
      throw const FormatException(
        'This run already saved a different Notepad draft.',
      );
    }
    return (source, saved.path);
  }
  if (!await opened.exists()) {
    await opened.create(exclusive: true);
    await opened.writeAsString(marker, flush: true);
  }
  signal.check();
  final process = await Process.start(worker.path, [opened.path]);
  final output = utf8.decoder.bind(process.stdout).join();
  final errors = utf8.decoder.bind(process.stderr).join();
  void Function()? detach;
  try {
    detach = signal.listen(() => process.kill());
    process.stdin.add(utf8.encode(content));
    await process.stdin.close();
    final status = await process.exitCode.timeout(const Duration(seconds: 12));
    signal.check();
    if (status != 0 || (await output).trim() != 'verified') {
      final message = (await errors).trim();
      throw FormatException(
        message.isEmpty
            ? 'Notepad returned no verified draft.'
            : clip(message, 240),
      );
    }
    final staging = File('${saved.path}.${makeId()}.pending');
    await staging.create(exclusive: true);
    try {
      await staging.writeAsString(content, flush: true);
      await staging.rename(saved.path);
    } finally {
      if (await staging.exists()) await staging.delete();
    }
    return (source, saved.path);
  } on TimeoutException {
    signal.check();
    throw const FormatException('Microsoft Notepad did not respond in time.');
  } on ProcessException {
    signal.check();
    throw const FormatException(
      'Microsoft Notepad exited before confirming the draft.',
    );
  } finally {
    detach?.call();
    process.kill();
  }
}
