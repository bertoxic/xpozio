import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'transport.dart';
import 'sources.dart';
import 'types.dart';

class WorkspaceApps {
  WorkspaceApps(this.workspace, this.runId);
  final Directory workspace;
  final String runId;
  static const outputFolder = 'windows-output';

  Future<Directory> _folder() async {
    final root = await workspace.resolveSymbolicLinks();
    final expected = Uri.directory(root)
        .resolve('$outputFolder/')
        .toFilePath()
        .replaceFirst(RegExp(r'[\\/]+$'), '');
    final directory = Directory(expected);
    await directory.create();
    final resolved = await directory.resolveSymbolicLinks();
    if (Platform.isWindows
        ? resolved.toLowerCase() != expected.toLowerCase()
        : resolved != expected) {
      throw const FormatException(
        'The output folder must be inside the workspace.',
      );
    }
    return directory;
  }

  String get imageName => 'Xpozio-$runId.bmp';

  Future<void> launch(WindowsApp app, StopSignal signal) async {
    if (app == WindowsApp.explorer) {
      await explorer('folder', signal);
      return;
    }
    final name = app.name;
    await _open('launch-$name', null, signal, appLabel: app.label);
  }

  static Future<WebBrowser> openBrowser(
    Uri address,
    WebBrowser browser,
    StopSignal signal,
  ) async {
    final approved = publicAddress(address.toString()).toString();
    for (final choice in {
      browser,
      WebBrowser.system,
      WebBrowser.chrome,
      WebBrowser.edge,
    }) {
      final (status, _) = await _runWorker([
        'browse-${choice.name}',
        approved,
      ], signal);
      if (status == 0) return choice;
    }
    throw FormatException('Windows could not open ${browser.label}.');
  }

  static Future<List<InstalledApp>> installed(StopSignal signal) async {
    final (status, output) = await _runWorker(
      ['list-installed'],
      signal,
      readOutput: true,
    );
    if (status != 0) {
      throw const FormatException('Windows could not list installed apps.');
    }
    return [
      for (final line in const LineSplitter().convert(output))
        if (line.split('\t') case [final id, final label])
          InstalledApp(id, label),
    ]..sort(
      (left, right) =>
          left.label.toLowerCase().compareTo(right.label.toLowerCase()),
    );
  }

  static Future<void> launchInstalled(
    InstalledApp app,
    StopSignal signal,
  ) async {
    final (status, _) = await _runWorker([
      'launch-installed',
      app.id,
      app.label,
    ], signal);
    if (status == 4) {
      throw const FormatException(
        'The registered app changed. Find it in Installed apps and try again.',
      );
    }
    if (status != 0) {
      throw FormatException('Windows could not open ${app.label}.');
    }
  }

  Future<String> paint(Json arguments, StopSignal signal) async {
    final bitmap = _bitmap(arguments);
    final directory = await _folder();
    final parent = directory.path;
    final file = File('$parent/$imageName');
    final existing = await FileSystemEntity.type(file.path, followLinks: false);
    if (existing == FileSystemEntityType.notFound) {
      final temporaryId = makeId();
      final staging = File('$parent/$imageName.$temporaryId.pending');
      await staging.create(exclusive: true);
      try {
        await staging.writeAsBytes(bitmap, flush: true);
        signal.check();
        await staging.rename(file.path);
      } finally {
        if (await staging.exists()) await staging.delete();
      }
    } else if (existing != FileSystemEntityType.file ||
        await file.length() != bitmap.length) {
      throw const FormatException(
        'This run already has a different image in its output folder.',
      );
    }
    if (!_sameBitmap(await file.readAsBytes(), bitmap)) {
      throw const FormatException(
        'The saved Paint image differs from the requested bitmap.',
      );
    }
    signal.check();
    return '$outputFolder/$imageName';
  }

  Future<Uint8List> readPaintImage() async {
    final directory = await _folder();
    final file = File('${directory.path}/$imageName');
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('The saved image could not be found.');
    }
    final input = await file.open();
    try {
      if (await input.length() > 54 + 512 * 512 * 3) {
        throw const FormatException('The saved image is too large to open.');
      }
      return await input.read(54 + 512 * 512 * 3);
    } finally {
      await input.close();
    }
  }

  Future<String> explorer(String target, StopSignal signal) async {
    final selection = target.replaceAll(r'\', '/');
    final scopedTarget = switch (selection) {
      outputFolder || '$outputFolder/' => 'folder',
      _
          when selection == imageName ||
              selection == '$outputFolder/$imageName' =>
        'image',
      _ => selection,
    };
    final directory = await _folder();
    switch (scopedTarget) {
      case 'folder':
        await _open('explorer-folder', directory.path, signal);
        return outputFolder;
      case 'image':
        final parent = directory.path;
        final file = File('$parent/$imageName');
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const FormatException(
            'Create this run’s Paint image before revealing it.',
          );
        }
        await _open('explorer-file', file.path, signal);
        return '$outputFolder/$imageName';
      default:
        throw const FormatException(
          'Choose folder or image for File Explorer.',
        );
    }
  }

  Future<void> _open(
    String action,
    String? path,
    StopSignal signal, {
    String? appLabel,
  }) async {
    final (status, _) = await _runWorker([action, ?path], signal);
    if (status != 0) {
      final app = appLabel ?? 'File Explorer';
      throw FormatException('Windows did not confirm opening $app.');
    }
  }

  static Future<(int, String)> _runWorker(
    List<String> arguments,
    StopSignal signal, {
    bool readOutput = false,
  }) async {
    final install = File(Platform.resolvedExecutable).parent.path;
    final worker = File('$install/xpozio_workspace.exe');
    if (!worker.existsSync()) {
      throw const FormatException(
        'This action requires the complete Xpozio Windows release.',
      );
    }
    signal.check();
    final process = await Process.start(worker.path, arguments);
    final output = StringBuffer();
    final stdoutDone = readOutput
        ? process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .forEach((chunk) {
                if (output.length < 2 * 1024 * 1024) output.write(chunk);
                if (output.length >= 2 * 1024 * 1024) process.kill();
              })
        : process.stdout.drain<void>();
    unawaited(process.stderr.drain<void>());
    void Function()? detach;
    try {
      detach = signal.listen(() => process.kill());
      final status = await process.exitCode
          .then((code) async {
            if (readOutput) await stdoutDone;
            return code;
          })
          .timeout(const Duration(seconds: 10));
      signal.check();
      return (status, output.toString());
    } on TimeoutException {
      signal.check();
      throw const FormatException(
        'Windows did not respond to the app action in time.',
      );
    } finally {
      detach?.call();
      process.kill();
    }
  }
}

bool _sameBitmap(Uint8List first, Uint8List second) {
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    if (first[i] != second[i]) return false;
  }
  return true;
}

int _integer(Json arguments, String key, int min, int max) {
  final value = arguments[key];
  if (value is! int || value < min || value > max) {
    throw FormatException('$key must be a whole number between $min and $max.');
  }
  return value;
}

int _color(Json arguments, String key) {
  final value = requiredText(arguments, key, max: 7);
  if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
    throw FormatException('$key must be a hexadecimal color such as #442266.');
  }
  return int.parse(value.substring(1), radix: 16);
}

Uint8List _bitmap(Json arguments) {
  final width = _integer(arguments, 'width', 32, 512);
  final height = _integer(arguments, 'height', 32, 512);
  final pitch = (width * 3 + 3) & ~3;
  final pixels = pitch * height;
  final bitmap = ByteData(54 + pixels)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, 54 + pixels, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, width, Endian.little)
    ..setInt32(22, -height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 24, Endian.little)
    ..setUint32(34, pixels, Endian.little);
  void fill(int x, int y, int w, int h, int color, {bool ellipse = false}) {
    final bytes = bitmap.buffer.asUint8List();
    for (var row = 0; row < h; row++) {
      for (var column = 0; column < w; column++) {
        if (ellipse) {
          final dx = (column + 0.5) * 2 / w - 1;
          final dy = (row + 0.5) * 2 / h - 1;
          if (dx * dx + dy * dy > 1) continue;
        }
        final index = 54 + (y + row) * pitch + (x + column) * 3;
        bytes[index] = color & 255;
        bytes[index + 1] = (color >> 8) & 255;
        bytes[index + 2] = color >> 16;
      }
    }
  }

  fill(0, 0, width, height, _color(arguments, 'background'));
  final shapes = arguments['shapes'];
  if (shapes is! List || shapes.length > 12) {
    throw const FormatException('Use at most 12 shapes.');
  }
  for (final shape in shapes.map(object)) {
    onlyKeys(shape, {'type', 'x', 'y', 'width', 'height', 'color'});
    final x = _integer(shape, 'x', 0, width - 1);
    final y = _integer(shape, 'y', 0, height - 1);
    final w = _integer(shape, 'width', 1, width - x);
    final h = _integer(shape, 'height', 1, height - y);
    final type = shape['type'];
    if (type != 'rectangle' && type != 'ellipse') {
      throw const FormatException(
        'Choose rectangle or ellipse for each shape.',
      );
    }
    fill(x, y, w, h, _color(shape, 'color'), ellipse: type == 'ellipse');
  }
  return bitmap.buffer.asUint8List();
}
