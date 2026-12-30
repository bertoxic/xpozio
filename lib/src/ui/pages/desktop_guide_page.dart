import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/desktop_guide.dart';
import '../../core/providers.dart';
import '../../core/transport.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';

class DesktopGuidePage extends StatefulWidget {
  const DesktopGuidePage({
    super.key,
    required this.control,
    this.objective = '',
  });
  final Controller control;
  final String objective;

  @override
  State<DesktopGuidePage> createState() => _DesktopGuidePageState();
}

class _DesktopGuidePageState extends State<DesktopGuidePage> {
  late final TextEditingController _objective;
  List<Json> _windows = [];
  int? _selected;
  bool _vision = true;
  DesktopFrame? _frame;
  List<ScreenMark> _marks = [];
  DesktopProposal? _proposal;
  final _approved = <String>[];
  (ModelInfo, bool)? _model;
  String? _error, _activity, _outcome, _sessionObjective;
  StopSignal? _signal;
  Timer? _watch;

  bool get _busy => _signal != null;
  bool get _pending => _proposal != null && !_proposal!.terminal;

  @override
  void initState() {
    super.initState();
    _objective = TextEditingController(text: widget.objective);
    widget.control.desktopEmergencyStop = _stopSession;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    widget.control.desktopEmergencyStop = null;
    _watch?.cancel();
    _signal?.stop();
    widget.control.setInteractiveActivity(null);
    _objective.dispose();
    super.dispose();
  }

  void _stopSession() {
    _signal?.stop();
    _watch?.cancel();
    if (!mounted) return;
    setState(() {
      _watch = null;
      _proposal = null;
      _sessionObjective = null;
      _outcome = 'Desktop guidance stopped.';
    });
    widget.control.setInteractiveActivity(null);
  }

  void _showActivity(String title) {
    if (!mounted) return;
    setState(() => _activity = title);
    widget.control.setInteractiveActivity(title, _signal);
  }

  Future<void> _perform(
    String title,
    Future<void> Function(StopSignal) action,
  ) async {
    if (_busy) return;
    final signal = _signal = StopSignal();
    _error = null;
    _showActivity(title);
    try {
      await action(signal);
    } on Interrupted {
      if (mounted) _outcome = 'Desktop guidance stopped.';
    } catch (error) {
      if (mounted) _error = readableError(error);
    } finally {
      _signal = null;
      if (mounted) {
        setState(() => _activity = null);
        widget.control.setInteractiveActivity(
          _pending ? 'Reviewing a desktop action' : null,
        );
      }
    }
  }

  Future<void> _refresh() => _perform('Listing open windows', (signal) async {
    final windows = await widget.control.guideWindows();
    if (!mounted) return;
    _windows = windows;
    if (!_windows.any((item) => item['id'] == _selected)) _selected = null;
  });

  Future<void> _start({required bool suggest}) =>
      _perform('Observing the selected window', (signal) async {
        if (_selected == null) return;
        _proposal = null;
        _frame = null;
        _marks = [];
        _approved.clear();
        _outcome = null;
        _sessionObjective = null;
        _model = null;
        if (suggest) {
          _sessionObjective = redact(
            requiredText(
              {'objective': _objective.text},
              'objective',
              max: 3000,
              multiline: true,
            ),
          );
        }
        await _cycle(signal);
      });

  Future<void> _toggleWatch() async {
    if (_watch != null) {
      setState(() {
        _watch!.cancel();
        _watch = null;
      });
      return;
    }
    await _start(suggest: false);
    if (!mounted || _frame == null || _error != null) return;
    setState(() {
      _watch = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!mounted || _busy) return;
        await _perform('Refreshing the selected window', _cycle);
        if (mounted && _error != null && _watch != null) await _toggleWatch();
      });
    });
  }

  Future<void> _cycle(StopSignal signal) async {
    final frame = await DesktopFrame.capture(_selected!, signal);
    if (_frame case final previous? when !previous.sameWindow(frame)) {
      throw const FormatException(
        'The authorized window closed. Select a new window.',
      );
    }
    final controls = await widget.control.guideInspect(frame.nativeScope);
    signal.check();
    if (!mounted) return;
    setState(() {
      _frame = frame;
      _marks = frame.marks(controls);
    });
    final objective = _sessionObjective;
    if (objective == null) return;
    if (_approved.length >= 12) {
      _outcome =
          'The session reached 12 approved inputs. Review the window before continuing.';
      return;
    }
    final configured = widget.control.provider;
    final provider = configured.kind == ProviderKind.ollama && configured.local
        ? OllamaProvider(configured)
        : OllamaProvider(const ProviderConfig());
    _showActivity('Planning the next desktop action');
    final (model, vision) = _model ??= await desktopModel(
      provider,
      _vision,
      signal,
    );
    String? image;
    if (vision) {
      final codec = await ui.instantiateImageCodec(frame.image);
      try {
        final decoded = (await codec.getNextFrame()).image;
        try {
          final png = await decoded.toByteData(format: ui.ImageByteFormat.png);
          if (png != null) image = base64Encode(png.buffer.asUint8List());
        } finally {
          decoded.dispose();
        }
      } finally {
        codec.dispose();
      }
    }
    Future<DesktopProposal> propose(String? screenshot) => proposeDesktop(
      provider: provider,
      model: model,
      frame: frame,
      marks: _marks,
      objective: objective,
      approved: _approved,
      imageBase64: screenshot,
      signal: signal,
    );
    DesktopProposal candidate;
    try {
      candidate = await propose(image);
    } on Object catch (error) {
      if (image == null ||
          (error is! RequestFailure && error is! FormatException)) {
        rethrow;
      }
      signal.check();
      _showActivity('Using OCR and accessibility labels');
      _model = (model, false);
      candidate = await propose(null);
    }
    signal.check();
    if (!mounted) return;
    if (candidate.terminal) {
      _outcome = candidate.kind == 'finish'
          ? 'The model suggests this is complete. ${candidate.reason}'
          : candidate.reason;
    } else {
      _proposal = candidate;
    }
  }

  Future<void> _approve() => _perform('Rechecking the approved desktop input', (
    signal,
  ) async {
    final proposal = _proposal;
    final previous = _frame;
    if (proposal == null || previous == null || proposal.terminal) return;
    _proposal = null;
    final current = await DesktopFrame.capture(previous.window, signal);
    signal.check();
    if (!mounted) return;
    if (!previous.sameWindow(current) ||
        previous.title != current.title ||
        previous.width != current.width ||
        previous.height != current.height) {
      throw const FormatException(
        'The approved window changed. Observe and review a fresh action.',
      );
    }
    if (proposal.point case (
      final x,
      final y,
    ) when !previous.unchangedNear(current, x, y)) {
      throw const FormatException(
        'The proposed target changed. Observe and review a fresh action.',
      );
    }
    final targets = [?proposal.target, ?proposal.destination];
    if (targets.isNotEmpty) {
      final controls = await widget.control.guideInspect(current.nativeScope);
      signal.check();
      if (!mounted) return;
      final fresh = current.marks(controls);
      if (targets.any(
        (target) =>
            !previous.unchangedNear(
              current,
              target.center.$1,
              target.center.$2,
            ) ||
            !fresh.any(
              (mark) =>
                  mark.label == target.label &&
                  mark.role == target.role &&
                  mark.center == target.center,
            ),
      )) {
        throw const FormatException(
          'The marked control changed. Observe and review a fresh action.',
        );
      }
    }
    await widget.control.guideInput({
      ...previous.nativeScope,
      ...proposal.action,
    });
    _approved.add(
      proposal.kind == 'type'
          ? 'Typed approved text'
          : redact(proposal.description),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    signal.check();
    if (!mounted) return;
    _showActivity('Observing the updated window');
    await _cycle(signal);
  });

  void _reject() {
    setState(() {
      _proposal = null;
      _outcome = 'The proposed input was declined.';
    });
    widget.control.setInteractiveActivity(null);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PageTitle(
        'Desktop guide',
        'Inspect a Windows app or review AI-proposed actions one at a time.',
      ),
      const SizedBox(height: 18),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: DropdownButton<int>(
                    value: _selected,
                    isExpanded: true,
                    hint: const Text('Select an open app window'),
                    onChanged: _busy || _watch != null
                        ? null
                        : (value) {
                            _reject();
                            setState(() {
                              _selected = value;
                              _frame = null;
                              _outcome = null;
                            });
                          },
                    items: [
                      for (final entry in _windows)
                        DropdownMenuItem(
                          value: entry['id'] as int,
                          child: Text(
                            entry['title'] as String,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
                HintIconButton(
                  onPressed: _busy || _watch != null ? null : _refresh,
                  tooltip: 'Refresh windows',
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _objective,
              enabled: !_busy && !_pending,
              minLines: 2,
              maxLines: 4,
              maxLength: 3000,
              decoration: const InputDecoration(
                labelText: 'What should the AI do in this window?',
                counterText: '',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _vision,
              title: const Text('Use local vision when available'),
              subtitle: const Text('Window images stay on this computer.'),
              onChanged: _busy || _pending
                  ? null
                  : (value) => setState(() => _vision = value),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy || _watch != null || _selected == null
                      ? null
                      : () => _start(suggest: true),
                  child: const Text('Propose an action'),
                ),
                OutlinedButton(
                  onPressed: _busy || _watch != null || _selected == null
                      ? null
                      : () => _start(suggest: false),
                  child: const Text('Capture and read text'),
                ),
                OutlinedButton(
                  onPressed: _watch != null || !_busy && _selected != null
                      ? _toggleWatch
                      : null,
                  child: Text(
                    _watch == null ? 'Watch window' : 'Stop watching',
                  ),
                ),
                if (_busy)
                  TextButton(
                    onPressed: () => _signal?.stop(),
                    child: const Text('Stop'),
                  ),
              ],
            ),
            if (_activity != null) ...[
              const SizedBox(height: 10),
              Text(_activity!),
              const LinearProgressIndicator(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: context.palette.amber)),
            ],
            if (_outcome != null) ...[
              const SizedBox(height: 8),
              Text(_outcome!),
            ],
          ],
        ),
      ),
      if (_frame case final frame?) ...[
        const SizedBox(height: 14),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(frame.title, style: Theme.of(context).textTheme.titleLarge),
              Text(
                '${_marks.length - frame.words.length} accessible labels · '
                '${frame.ocr ? '${frame.words.length} OCR words' : 'Windows OCR unavailable'}'
                '${_model == null ? '' : ' · ${_model!.$1.id}'}',
                style: TextStyle(color: context.palette.muted),
              ),
              const SizedBox(height: 10),
              if (_proposal case final proposal?) ...[
                Text(
                  proposal.description,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(proposal.reason),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : _approve,
                      child: const Text('Approve this input'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : _reject,
                      child: const Text('Decline'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 820,
                    maxHeight: 500,
                  ),
                  child: AspectRatio(
                    aspectRatio: frame.width / frame.height,
                    child: LayoutBuilder(
                      builder: (context, size) => Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(
                            frame.image,
                            fit: BoxFit.fill,
                            gaplessPlayback: true,
                          ),
                          if (_proposal?.point case (final x, final y))
                            Positioned(
                              left: (size.maxWidth * x / frame.width - 13)
                                  .clamp(0.0, size.maxWidth - 26),
                              top: (size.maxHeight * y / frame.height - 13)
                                  .clamp(0.0, size.maxHeight - 26),
                              child: const Icon(
                                Icons.gps_fixed,
                                color: Colors.deepOrangeAccent,
                                size: 26,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (frame.words.isNotEmpty)
                ExpansionTile(
                  title: const Text('Recognized text'),
                  children: [
                    SelectableText(
                      frame.words.map((word) => word.label).join(' '),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    ],
  );
}
