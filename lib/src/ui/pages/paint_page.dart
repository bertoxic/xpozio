import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../controller.dart';
import '../design.dart';

enum _Tool {
  brush('Brush', Icons.brush_outlined),
  eraser('Eraser', Icons.auto_fix_normal_outlined),
  line('Line', Icons.show_chart),
  rectangle('Rectangle', Icons.crop_square),
  ellipse('Ellipse', Icons.circle_outlined),
  clear('Clear canvas', Icons.delete_outline);

  const _Tool(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _Stroke {
  _Stroke(this.tool, this.color, this.width, this.points);

  final _Tool tool;
  final Color color;
  final double width;
  final List<Offset> points;
}

class PaintPage extends StatefulWidget {
  const PaintPage({super.key, this.runImage, required this.loadRunImage});

  final (String, int)? runImage;
  final Future<Uint8List> Function(String runId) loadRunImage;

  @override
  State<PaintPage> createState() => _PaintPageState();
}

class _PaintPageState extends State<PaintPage> {
  static const _colors = <String, Color>{
    'Ink': Color(0xff1c2530),
    'White': Colors.white,
    'Red': Color(0xffdf393e),
    'Orange': Color(0xffeb8127),
    'Yellow': Color(0xffffce42),
    'Green': Color(0xff27a56c),
    'Blue': Color(0xff3867db),
    'Purple': Color(0xff8252c8),
  };
  static const _blankSize = Size(960, 600);
  static const _maxFileBytes = 24 * 1024 * 1024;
  static const _maxImageSide = 2048;
  static const _importFormats = XTypeGroup(
    label: 'Images',
    extensions: ['png', 'jpg', 'jpeg', 'bmp'],
    uniformTypeIdentifiers: ['public.png', 'public.jpeg', 'com.microsoft.bmp'],
    mimeTypes: ['image/png', 'image/jpeg', 'image/bmp'],
  );
  static const _pngFormat = XTypeGroup(
    label: 'PNG image',
    extensions: ['png'],
    uniformTypeIdentifiers: ['public.png'],
    mimeTypes: ['image/png'],
  );

  final _strokes = <_Stroke>[];
  final _redo = <_Stroke>[];
  _Stroke? _preview;
  _Stroke? _savedRevision;
  ui.Image? _image;
  _Tool _tool = _Tool.brush;
  Color _color = _colors.values.first;
  double _width = 5;
  bool _busy = false;
  (String, int)? _handledRunImage;
  String? _status;
  String? _imageName;

  Size get _size => _image == null
      ? _blankSize
      : Size(_image!.width.toDouble(), _image!.height.toDouble());

  @override
  void initState() {
    super.initState();
    _queueRunImage();
  }

  @override
  void didUpdateWidget(PaintPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.runImage != oldWidget.runImage) _queueRunImage();
  }

  void _queueRunImage() {
    final request = widget.runImage;
    if (request == null || request == _handledRunImage || _busy) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _busy ||
          widget.runImage != request ||
          request == _handledRunImage) {
        return;
      }
      _handledRunImage = request;
      final runId = request.$1;
      unawaited(
        _replace(() async {
          return (await widget.loadRunImage(runId), 'Xpozio-$runId.bmp');
        }),
      );
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _replace(Future<(Uint8List, String)?> Function() read) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final input = await read();
      if (input == null || !mounted) return;
      if (_strokes.lastOrNull != _savedRevision) {
        final discard = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Replace the current drawing?'),
            content: const Text('Your unsaved changes will be lost.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Keep drawing'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Replace'),
              ),
            ],
          ),
        );
        if (discard != true || !mounted) return;
      }
      final (bytes, name) = input;
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      ui.ImageDescriptor? descriptor;
      ui.Codec? codec;
      try {
        descriptor = await ui.ImageDescriptor.encoded(buffer);
        final longestSide = math.max(descriptor.width, descriptor.height);
        if (longestSide > _maxImageSide) {
          throw const FormatException(
            'Choose an image up to 2048 pixels on each side.',
          );
        }
        codec = await descriptor.instantiateCodec();
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        final previous = _image;
        setState(() {
          _image = frame.image;
          _imageName = name;
          _strokes.clear();
          _redo.clear();
          _savedRevision = null;
          _preview = null;
          _status = null;
        });
        previous?.dispose();
      } finally {
        codec?.dispose();
        descriptor?.dispose();
        buffer.dispose();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _status = 'Could not open image. ${readableError(error)}',
        );
      }
    } finally {
      _finishFileAction();
    }
  }

  Future<void> _open() => _replace(() async {
    final file = await openFile(acceptedTypeGroups: [_importFormats]);
    if (file == null) return null;
    if (await file.length() > _maxFileBytes) {
      throw const FormatException('Choose an image smaller than 24 MB.');
    }
    return (await file.readAsBytes(), file.name);
  });

  Future<void> _export() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final name =
          _imageName?.replaceFirst(RegExp(r'\.[^.]+$'), '') ?? 'drawing';
      final location = await getSaveLocation(
        suggestedName: '$name.png',
        acceptedTypeGroups: [_pngFormat],
      );
      if (location == null || !mounted) return;
      final size = _size;
      final recorder = ui.PictureRecorder();
      _DrawingPainter(_image, _strokes, null).paint(Canvas(recorder), size);
      final picture = recorder.endRecording();
      final ui.Image image;
      try {
        image = await picture.toImage(size.width.toInt(), size.height.toInt());
      } finally {
        picture.dispose();
      }
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw const FormatException('PNG encoding failed.');
        await XFile.fromData(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          mimeType: 'image/png',
        ).saveTo(location.path);
        if (mounted) {
          setState(() {
            _savedRevision = _strokes.lastOrNull;
            _status = 'PNG saved.';
          });
        }
      } finally {
        image.dispose();
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Could not save PNG. ${readableError(error)}');
      }
    } finally {
      _finishFileAction();
    }
  }

  void _finishFileAction() {
    if (!mounted) return;
    setState(() => _busy = false);
    _queueRunImage();
  }

  void _start(Offset position) {
    setState(() => _preview = _Stroke(_tool, _color, _width, [position]));
  }

  void _extend(Offset position) {
    final stroke = _preview;
    if (stroke == null) return;
    final size = _size;
    final point = Offset(
      position.dx.clamp(0, size.width).toDouble(),
      position.dy.clamp(0, size.height).toDouble(),
    );
    setState(() {
      if (stroke.points.length == 2 &&
          stroke.tool != _Tool.brush &&
          stroke.tool != _Tool.eraser) {
        stroke.points[1] = point;
      } else {
        stroke.points.add(point);
      }
    });
  }

  void _commit() {
    final stroke = _preview;
    if (stroke == null) return;
    setState(() {
      _preview = null;
      _strokes.add(stroke);
      _redo.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = _size;
    final maxCanvasHeight = (MediaQuery.sizeOf(context).height - 330).clamp(
      180.0,
      560.0,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle(
          'Paint',
          _imageName ?? 'Draw, edit an image, or export your canvas.',
          action: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _open,
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: const Text('Open image'),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : _export,
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('Save as PNG'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final tool in _Tool.values.where(
                    (tool) => tool != _Tool.clear,
                  ))
                    ChoiceChip(
                      avatar: Icon(tool.icon, size: 16),
                      label: Text(tool.label),
                      selected: _tool == tool,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() => _tool = tool),
                    ),
                  HintIconButton(
                    tooltip: 'Undo',
                    onPressed: _busy || _strokes.isEmpty
                        ? null
                        : () =>
                              setState(() => _redo.add(_strokes.removeLast())),
                    icon: const Icon(Icons.undo),
                  ),
                  HintIconButton(
                    tooltip: 'Redo',
                    onPressed: _busy || _redo.isEmpty
                        ? null
                        : () =>
                              setState(() => _strokes.add(_redo.removeLast())),
                    icon: const Icon(Icons.redo),
                  ),
                  HintIconButton(
                    tooltip: 'Clear canvas',
                    onPressed:
                        _busy ||
                            (_image == null && _strokes.isEmpty) ||
                            _strokes.lastOrNull?.tool == _Tool.clear
                        ? null
                        : () {
                            _preview = _Stroke(
                              _Tool.clear,
                              Colors.white,
                              0,
                              [],
                            );
                            _commit();
                          },
                    icon: Icon(_Tool.clear.icon),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final swatch in _colors.entries)
                    HintIconButton(
                      tooltip: swatch.key,
                      isSelected: _color == swatch.value,
                      onPressed: _busy
                          ? null
                          : () => setState(() => _color = swatch.value),
                      icon: Icon(Icons.circle, color: swatch.value),
                      selectedIcon: Icon(
                        Icons.radio_button_checked,
                        color: swatch.value,
                      ),
                    ),
                  SizedBox(
                    width: 165,
                    child: Slider(
                      value: _width,
                      min: 1,
                      max: 40,
                      divisions: 39,
                      label: '${_width.round()} px',
                      semanticFormatterCallback: (width) =>
                          'Stroke width ${width.round()} pixels',
                      onChanged: _busy
                          ? null
                          : (width) => setState(() => _width = width),
                    ),
                  ),
                  Text('${_width.round()} px'),
                ],
              ),
              const SizedBox(height: 12),
              if (_busy) const LinearProgressIndicator(minHeight: 3),
              LayoutBuilder(
                builder: (context, bounds) => SizedBox(
                  width: bounds.maxWidth,
                  height: math.min(
                    maxCanvasHeight,
                    bounds.maxWidth * size.height / size.width,
                  ),
                  child: FittedBox(
                    fit: BoxFit.contain,
                    alignment: Alignment.topLeft,
                    child: MouseRegion(
                      cursor: _busy
                          ? SystemMouseCursors.wait
                          : SystemMouseCursors.precise,
                      child: GestureDetector(
                        onTapUp: _busy
                            ? null
                            : (event) {
                                _start(event.localPosition);
                                _commit();
                              },
                        onPanStart: _busy
                            ? null
                            : (event) => _start(event.localPosition),
                        dragStartBehavior: DragStartBehavior.down,
                        onPanUpdate: _busy
                            ? null
                            : (event) => _extend(event.localPosition),
                        onPanEnd: _busy ? null : (_) => _commit(),
                        onPanCancel: _busy
                            ? null
                            : () => setState(() => _preview = null),
                        child: RepaintBoundary(
                          child: CustomPaint(
                            size: size,
                            painter: _DrawingPainter(
                              _image,
                              _strokes,
                              _preview,
                            ),
                            child: SizedBox.fromSize(size: size),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _status ?? '${size.width.toInt()} × ${size.height.toInt()} px',
                style: TextStyle(color: context.palette.muted),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DrawingPainter extends CustomPainter {
  const _DrawingPainter(this.image, this.strokes, this.preview);

  final ui.Image? image;
  final List<_Stroke> strokes;
  final _Stroke? preview;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);
    canvas.drawRect(bounds, Paint()..color = Colors.white);
    if (image case final background?) {
      canvas.drawImage(background, Offset.zero, Paint());
    }
    for (final stroke in strokes) {
      _draw(canvas, bounds, stroke);
    }
    if (preview case final stroke?) _draw(canvas, bounds, stroke);
    canvas.restore();
  }

  void _draw(Canvas canvas, Rect bounds, _Stroke stroke) {
    if (stroke.tool == _Tool.clear) {
      canvas.drawRect(bounds, Paint()..color = Colors.white);
      return;
    }
    final first = stroke.points.first;
    final last = stroke.points.last;
    final paint = Paint()
      ..color = stroke.tool == _Tool.eraser ? Colors.white : stroke.color
      ..strokeWidth = stroke.width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (stroke.points.length == 1) {
      canvas.drawCircle(first, stroke.width / 2, paint);
      return;
    }
    paint.style = PaintingStyle.stroke;
    switch (stroke.tool) {
      case _Tool.line:
        canvas.drawLine(first, last, paint);
      case _Tool.rectangle:
        canvas.drawRect(Rect.fromPoints(first, last), paint);
      case _Tool.ellipse:
        canvas.drawOval(Rect.fromPoints(first, last), paint);
      case _Tool.brush:
      case _Tool.eraser:
        final path = Path()..moveTo(first.dx, first.dy);
        for (final point in stroke.points.skip(1)) {
          path.lineTo(point.dx, point.dy);
        }
        canvas.drawPath(path, paint);
      case _Tool.clear:
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _DrawingPainter oldDelegate) => true;
}
