import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/forms.dart';
import '../../core/task_route.dart';
import '../../core/transport.dart';
import '../../core/types.dart';
import '../controller.dart';
import '../design.dart';

class FormsPage extends StatefulWidget {
  const FormsPage({
    super.key,
    required this.control,
    required this.initialAddress,
    required this.initialInstructions,
    this.automatic = false,
    this.onApplicationStatus,
    this.onApplicationConfirmed,
    this.onReturnToRun,
  });
  final Controller control;
  final String initialAddress;
  final String initialInstructions;
  final bool automatic;
  final void Function(String, String)? onApplicationStatus;
  final VoidCallback? onApplicationConfirmed;
  final VoidCallback? onReturnToRun;

  @override
  State<FormsPage> createState() => _FormsPageState();
}

class _FormsPageState extends State<FormsPage> {
  late final _address = TextEditingController(text: widget.initialAddress);
  late final _instructions = TextEditingController(
    text: widget.initialInstructions,
  );
  BrowserForms? _session;
  StopSignal? _draftSignal;
  bool _applicationSubmitted = false;
  List<Json> _forms = [];
  List<Json> _tabs = [];
  List<Json> _links = [];
  int? _activeTab;
  Json? _form;
  String? _origin;
  String? _operation;
  String? _waitingActivity;
  String? _status;
  List<String> _applicationLabels = const [];
  Json? _pendingSite;
  final _values = <int, String>{};
  final _attachments = <int, List<FormAttachment>>{};
  int _step = 1;
  int _editorRevision = 0;
  bool get _busy => _operation != null;
  bool get _jobApplication => widget.onApplicationConfirmed != null;

  @override
  void initState() {
    super.initState();
    if (widget.automatic && widget.initialAddress.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_open());
      });
    }
  }

  void _setOperation(
    String operation, {
    bool clearMessage = false,
    String? activity,
  }) {
    setState(() {
      _operation = operation;
      if (clearMessage) _status = null;
    });
    widget.control.setFormActivity(activity ?? operation);
  }

  Future<void> _perform(
    String operation,
    Future<void> Function() action,
  ) async {
    if (_busy) return;
    _setOperation(operation, clearMessage: true);
    try {
      await action();
    } on Interrupted {
      if (mounted) _status = 'Browser task cancelled.';
    } catch (error) {
      if (mounted) _status = readableError(error);
    } finally {
      if (mounted) {
        setState(() => _operation = null);
        widget.control.setFormActivity(_waitingActivity);
      }
    }
  }

  Future<void> _open() => _perform('Opening browser', () async {
    final address = _address.text.trim();
    final worker = await BrowserForms.launch();
    if (!mounted) {
      await worker.close();
      return;
    }
    _session = worker;
    try {
      final result = await worker.open(
        address,
        browser: requestedBrowser(_instructions.text),
      );
      if (mounted) _openedSite(result);
    } catch (_) {
      _session = null;
      await worker.close();
      rethrow;
    }
    if (mounted && _jobApplication) {
      widget.onApplicationStatus?.call(
        'Application browser opened',
        _origin ?? '',
      );
      await _findCurrent(draft: false);
    }
  });

  Future<void> _close() => _perform('Closing browser', () async {
    final worker = _session;
    _session = null;
    _origin = null;
    _waitingActivity = null;
    _pendingSite = null;
    _forms = [];
    _readTabs(const {});
    _applicationLabels = const [];
    _select(null);
    _instructions.clear();
    await worker?.close();
  });

  Future<void> _inspect() => _perform('Inspecting form', () async {
    _waitingActivity = null;
    _pendingSite = null;
    _forms = [];
    _select(null);
    final worker = _session!;
    List<Json> forms;
    try {
      final view = _tabs.isEmpty ? await worker.browse() : await worker.switchTab(_activeTab!);
      if (!mounted) return;
      _readTabs(view);
      _step = view['step'] as int? ?? _step;
      forms = (view['forms'] as List).map(object).toList();
      if (forms.isEmpty) forms = await worker.inspect();
    } on FormatException {
      forms = await worker.inspect();
    }
    if (!mounted) return;
    if (_jobApplication) forms = forms.where(isJobApplicationForm).toList();
    _forms = forms;
    _select(forms.firstOrNull);
    if (forms.isEmpty) {
      _status = 'No supported form was found on the current page.';
    }
  });

  Future<void> _find() =>
      _perform('Checking the current page', () => _findCurrent(draft: true));

  Future<void> _findCurrent({required bool draft}) async {
    if (_jobApplication) {
      _applicationLabels = const [];
      _setOperation('Checking the application page');
      final preview = await _session!.preview();
      if (!mounted) return;
      final title = redact((preview['title'] as String?)?.trim() ?? '');
      _applicationLabels = (preview['applicationLabels'] as List? ?? const [])
          .whereType<String>()
          .take(20)
          .map(redact)
          .toList();
      final page = title.isEmpty ? '' : '$title. ';
      switch (preview['state']) {
        case 'signIn':
          _waitingActivity = 'Waiting for application sign-in';
          _status =
              '${page}Sign in in the browser, then select Continue after sign-in.';
          widget.onApplicationStatus?.call('Application sign-in needed', title);
          return;
        case 'otherSite':
          _waitingActivity = 'Waiting for the application site';
          _status =
              'The browser moved to ${preview['origin']}. Finish sign-in and return to the application, or select Open another site to continue there.';
          widget.onApplicationStatus?.call(
            'Browser redirected',
            preview['origin'] as String? ?? '',
          );
          return;
        case 'loading':
          _waitingActivity = 'Waiting for the application page';
          _status =
              'The browser is open and the page is still loading. Select Continue after sign-in once the page is ready.';
          return;
      }
    }
    _waitingActivity = null;
    _pendingSite = null;
    _forms = [];
    _select(null);
    final signal = _draftSignal = StopSignal();
    try {
      final result = await findSignedInForm(
        browser: _session!,
        current: widget.control.provider,
        instructions: _instructions.text,
        jobApplication: _jobApplication,
        signal: signal,
        availableBytes: widget.control.metrics['memoryFree'] as int?,
        onPage: (title, hops) {
          if (mounted) {
            _setOperation(
              'Finding a form · $title ($hops links followed)',
              activity: 'Finding the form',
            );
          }
        },
      );
      if (!mounted) return;
      if (result.handoff case final Json handoff) {
        _offerSite(handoff);
        return;
      }
      _step = result.step;
      _readTabs(result.view);
      _forms = result.forms;
      _select(
        _forms.where((form) => form['id'] == result.selected).firstOrNull ??
            _forms.firstOrNull,
      );
      final form = _form;
      if (result.selected != null && form != null) {
        widget.onApplicationStatus?.call(
          'Application form inspected',
          '${form['title']} · ${formFields(form).length} fields',
        );
        if (draft) {
          _setOperation('Drafting the form values locally');
          await _draftValues(form, signal);
        } else {
          _status =
              'Found ${form['title']} with ${formFields(form).length} fields. Review the form or draft values with the local model.';
        }
      } else {
        _status = form == null && _applicationLabels.isNotEmpty
            ? 'Xpozio found the application fields. This form needs to be completed in the browser.'
            : form == null
            ? _jobApplication
                  ? 'No application fields were found on the current page. Open the individual posting or its Apply button in the browser and try again.'
                  : 'No supported form was found. Open the form in the browser and try again.'
            : 'Choose a form on this page or open the intended form in the sign-in browser.';
        if (_jobApplication && form == null) {
          widget.onApplicationStatus?.call(
            _applicationLabels.isEmpty
                ? 'No application fields found'
                : 'Application fields detected',
            _status!,
          );
        }
      }
    } finally {
      _draftSignal = null;
    }
  }

  void _openedSite(Json view) {
    _readTabs(const {});
    _origin = view['origin'] as String;
    _step = view['step'] as int? ?? 1;
    _pendingSite = null;
    _waitingActivity = 'Waiting for sign-in';
    _forms = [];
    _applicationLabels = const [];
    _select(null);
    _status =
        view['notice'] as String? ??
        'Sign in in the browser, then return to continue the form.';
  }

  void _offerSite(Json handoff, {int? status}) {
    _pendingSite = handoff;
    _waitingActivity = 'Waiting to open the next site';
    _forms = [];
    _select(null);
    _status = status == null
        ? 'The next part of the form is on another site.'
        : 'The request returned HTTP $status. The site offered a continuation.';
  }

  Future<void> _continueSite() => _perform('Opening the next site', () async {
    final view = await _session!.continueSite(_pendingSite!['token'] as String);
    if (!mounted) return;
    _openedSite(view);
    if (_jobApplication) await _findCurrent(draft: false);
  });

  Future<void> _addSite() async {
    String address = '';
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Open another sign-in site'),
        content: TextField(
          autofocus: true,
          decoration: const InputDecoration(labelText: 'HTTPS address'),
          onChanged: (value) => address = value,
          onSubmitted: (value) => Navigator.pop(dialog, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, address),
            child: const Text('Open site'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    await _perform('Opening another site', () async {
      final view = await _session!.addSite(result);
      if (mounted) _openedSite(view);
    });
  }

  Future<void> _showBrowser() =>
      _perform('Bringing the browser forward', () => _session!.showBrowser());

  void _readTabs(Json view) {
    _tabs = (view['tabs'] as List? ?? const []).map(object).toList();
    _activeTab = view['activeTab'] as int?;
    _links = (view['links'] as List? ?? const []).map(object).toList();
  }

  Future<void> _navigateTab(Future<Json> Function(BrowserForms) action) =>
      _perform('Navigating the signed-in browser', () async {
        final view = await action(_session!);
        if (!mounted) return;
        _pendingSite = view['handoff'] as Json?;
        if (_pendingSite != null) return;
        _readTabs(view);
        _step = view['step'] as int? ?? _step;
        _applicationLabels = const [];
        _forms = (view['forms'] as List).map(object).toList();
        if (_jobApplication) _forms = _forms.where(isJobApplicationForm).toList();
        _select(_forms.firstOrNull);
        _status = view['title'] as String?;
      });

  void _select(Json? form) {
    _form = form;
    _editorRevision++;
    _values.clear();
    _attachments.clear();
    if (form != null) {
      for (final field in formFields(form)) {
        _values[field['id'] as int] = field['value'] as String;
      }
    }
  }

  Future<void> _draft() => _perform('Drafting with the local model', () async {
    final signal = _draftSignal = StopSignal();
    try {
      await _draftValues(_form!, signal);
    } finally {
      _draftSignal = null;
    }
  });

  Future<void> _draftValues(Json form, StopSignal signal) async {
    final drafted = await proposeFormValues(
      current: widget.control.provider,
      instructions: _instructions.text,
      form: form,
      signal: signal,
      availableBytes: widget.control.metrics['memoryFree'] as int?,
    );
    if (!mounted) return;
    _values.addAll(drafted);
    _editorRevision++;
    final count = drafted.length;
    _status = drafted.isEmpty
        ? 'The local model found no values to fill.'
        : 'Drafted $count field values. Review and edit them below.';
  }

  Future<void> _chooseFiles(
    Json field,
  ) => _perform('Choosing attachments', () async {
    final id = field['id'] as int;
    final List<XFile> sources;
    if (field['multiple'] == true) {
      sources = await openFiles();
    } else {
      final file = await openFile();
      sources = [?file];
    }
    if (!mounted || sources.isEmpty) return;
    final existing = [
      for (final entry in _attachments.entries)
        if (entry.key != id) ...entry.value,
    ];
    if (sources.length + existing.length > 3) {
      throw const FormatException('Choose at most three files.');
    }
    var total = existing.fold(0, (sum, file) => sum + file.bytes.length);
    final picked = <FormAttachment>[];
    for (final source in sources) {
      final length = await source.length();
      if (length < 1 ||
          length > FormAttachment.maximumFileBytes ||
          total + length > FormAttachment.maximumTotalBytes) {
        throw const FormatException(
          'Choose nonempty files up to 4 MB each and 8 MB total.',
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in source.openRead(0, length + 1)) {
        bytes.add(chunk);
      }
      if (bytes.length != length) {
        throw const FormatException(
          'A selected file changed while being read. Choose it again.',
        );
      }
      picked.add(FormAttachment(source.name, bytes.takeBytes()));
      total += length;
    }
    if (mounted) {
      _attachments[id] = picked;
      _status =
          'Files selected for this step. Xpozio will ask before sending them.';
    }
  });

  Future<void> _showStep(Json view, String message) async {
    final previous = _step;
    _step = view['step'] as int? ?? 1;
    _forms = (view['forms'] as List).map(object).toList();
    _select(_forms.firstOrNull);
    _status = message;
    final form = _form;
    if (_step <= previous ||
        form == null ||
        _instructions.text.trim().isEmpty ||
        !formFields(form).any((field) => field['type'] != 'file')) {
      return;
    }
    final signal = _draftSignal = StopSignal();
    _setOperation('Drafting step $_step');
    try {
      await _draftValues(form, signal);
    } finally {
      _draftSignal = null;
    }
  }

  Future<void> _review() => _perform('Preparing submission review', () async {
    final form = _form!;
    final worker = _session!;
    if (form['mode'] == 'script') {
      _setOperation('Preparing the form in the preview browser');
    }
    var review = await worker.stage(form['id'] as int, [
      for (final field in formFields(form))
        {'id': field['id'], 'value': _values[field['id']]!},
    ], attachments: _attachments);
    if (!mounted) return;
    if (review['kind'] == 'step') {
      await _showStep(
        object(review['view']),
        'Advanced to the next form step.',
      );
      return;
    }
    int? previousStatus;
    while (mounted) {
      final currentReview = review;
      widget.control.setFormActivity('Waiting for your approval');
      final outcome = await showDialog<({Json? result, String? error})>(
        context: context,
        barrierDismissible: false,
        builder: (context) => _SubmissionDialog(
          review: currentReview,
          submit: () {
            final files = currentReview['files'] as List? ?? const [];
            widget.control.setFormActivity(
              files.isNotEmpty
                  ? 'Uploading the approved files'
                  : 'Sending the approved form',
            );
            return worker.submitReviewed(currentReview['token'] as String);
          },
        ),
      );
      if (!mounted) return;
      if (outcome == null) {
        await worker.discardReview();
        if (previousStatus != null) {
          _status =
              'The earlier request returned HTTP $previousStatus. The follow-up was cancelled.';
        }
        return;
      }
      final response = outcome.result;
      final status = response?['status'] as int?;
      if (response?['nextReview'] case final Json nextReview) {
        previousStatus = status;
        review = nextReview;
        continue;
      }
      if (response?['handoff'] case final Json handoff) {
        _offerSite(handoff, status: status);
        return;
      }
      if (response?['view'] case final Json view) {
        final advanced = (view['step'] as int? ?? 1) > _step;
        final message = review['kind'] == 'upload' || review['external'] == true
            ? 'The upload service returned HTTP $status. Check this step before continuing.'
            : advanced
            ? 'The site opened the next form step.'
            : 'The site returned HTTP $status. Check this step before continuing.';
        await _showStep(view, message);
        return;
      }
      _forms = [];
      _select(null);
      _applicationSubmitted =
          widget.onApplicationConfirmed != null &&
          outcome.error == null &&
          status != null &&
          status >= 200 &&
          status < 400 &&
          currentReview['kind'] == 'submit' &&
          currentReview['external'] != true;
      _status =
          outcome.error ??
          (response?['notice'] as String?) ??
          'The site returned HTTP $status. Check its confirmation in the browser.';
      return;
    }
  });

  @override
  void dispose() {
    widget.control.setFormActivity(null);
    _draftSignal?.stop();
    final worker = _session;
    if (worker != null) unawaited(worker.close());
    _address.dispose();
    _instructions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final form = _form;
    final hasSession = _session != null;
    final missing = form == null
        ? const <Json>[]
        : formFields(form).where((field) {
            if (field['required'] != true) return false;
            final id = field['id'] as int;
            return field['type'] == 'file'
                ? (_attachments[id]?.isEmpty ?? true) &&
                      ((field['attached'] as List?)?.isEmpty ?? true)
                : _values[id]?.trim().isEmpty ?? true;
          }).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle(
          'Web forms',
          'Sign in and let Xpozio find the form. Review each upload, submission, and move to another site.',
          action: hasSession
              ? OutlinedButton(
                  onPressed: _busy ? null : _close,
                  child: const Text('Close session'),
                )
              : null,
        ),
        const SizedBox(height: 20),
        if (widget.onReturnToRun != null) ...[
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy ? null : widget.onReturnToRun,
                child: const Text('Back to run'),
              ),
              if (_applicationSubmitted)
                FilledButton(
                  onPressed: _busy ? null : widget.onApplicationConfirmed,
                  child: const Text('I verified the application was submitted'),
                ),
            ],
          ),
          const SizedBox(height: 14),
        ],
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!hasSession) ...[
                TextField(
                  controller: _address,
                  enabled: !_busy && Platform.isWindows,
                  decoration: const InputDecoration(
                    labelText: 'Site address',
                    hintText: 'https://example.com',
                  ),
                  onSubmitted: (_) => _open(),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: _busy || !Platform.isWindows ? null : _open,
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Open sign-in browser'),
                  ),
                ),
              ] else ...[
                SelectableText(_origin ?? 'Opening browser…'),
                const SizedBox(height: 6),
                Text(
                  'Sign in in the browser and leave one tab from this site open.',
                  style: TextStyle(color: context.palette.muted),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _instructions,
                  enabled: !_busy,
                  maxLength: 3000,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Instructions for the local model',
                    hintText:
                        'Which form should Xpozio find, and what should it enter?',
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy || _origin == null ? null : _find,
                      icon: const Icon(Icons.travel_explore),
                      label: Text(
                        widget.automatic
                            ? 'Continue after sign-in'
                            : 'Find form with AI',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy || _origin == null ? null : _inspect,
                      icon: const Icon(Icons.fact_check_outlined),
                      label: const Text('Inspect open form'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy || _origin == null ? null : _showBrowser,
                      icon: const Icon(Icons.web_asset_outlined),
                      label: const Text('Show browser'),
                    ),
                    OutlinedButton(
                      onPressed: _busy || _origin == null ? null : _addSite,
                      child: const Text('Open another site'),
                    ),
                    if (_draftSignal case final signal?)
                      TextButton(
                        onPressed: signal.stop,
                        child: const Text('Cancel browser task'),
                      ),
                  ],
                ),
              ],
              if (_operation case final String operation) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(minHeight: 3),
                const SizedBox(height: 6),
                Text(operation),
              ],
              if (_status case final String status) ...[
                const SizedBox(height: 12),
                SelectableText(status),
              ],
            ],
          ),
        ),
        if (_tabs.isNotEmpty && _pendingSite == null) ...[
          const SizedBox(height: 14),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Signed-in tabs', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final tab in _tabs)
                      InputChip(
                        label: Text(clip(tab['title'] as String, 60)),
                        selected: tab['id'] == _activeTab,
                        onSelected: _busy || tab['id'] == _activeTab
                            ? null
                            : (_) => _navigateTab((browser) => browser.switchTab(tab['id'] as int)),
                        onDeleted: _busy || _tabs.length == 1
                            ? null
                            : () => _navigateTab((browser) => browser.closeTab(tab['id'] as int)),
                      ),
                  ],
                ),
                if (_links.isNotEmpty)
                  ExpansionTile(
                    key: const PageStorageKey('signed-in-visible-links'),
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Links on this page'),
                    children: [
                      for (final link in _links)
                        ListTile(
                          title: Text(link['label'] as String),
                          subtitle: link['site'] is String ? Text(link['site'] as String) : null,
                          onTap: _busy ? null : () => _navigateTab((browser) => browser.follow(link['id'] as int)),
                          trailing: link['site'] != null
                              ? null
                              : HintIconButton(
                                  tooltip: 'Open in a new signed-in tab',
                                  icon: const Icon(Icons.open_in_new),
                                  onPressed: _busy || _tabs.length >= 4
                                      ? null
                                      : () => _navigateTab(
                                          (browser) =>
                                              browser.openTab(link['id'] as int),
                                        ),
                                ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
        if (form == null && _applicationLabels.isNotEmpty && !_busy) ...[
          const SizedBox(height: 14),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Application fields found',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                SelectableText(_applicationLabels.join('\n')),
              ],
            ),
          ),
        ],
        if (_pendingSite case final Json site) ...[
          const SizedBox(height: 14),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Continue to another site'),
                const SizedBox(height: 6),
                SelectableText(site['origin'] as String),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _continueSite,
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open next site'),
                ),
              ],
            ),
          ),
        ],
        if (form != null) ...[
          const SizedBox(height: 14),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_forms.length > 1)
                  DropdownButtonFormField<int>(
                    key: ValueKey(_forms),
                    initialValue: form['id'] as int,
                    decoration: const InputDecoration(
                      labelText: 'Form on the page',
                    ),
                    items: [
                      for (final row in _forms)
                        DropdownMenuItem(
                          value: row['id'] as int,
                          child: Text(row['title'] as String),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (id) => setState(
                            () => _select(
                              _forms.firstWhere((row) => row['id'] == id),
                            ),
                          ),
                  )
                else
                  Text(
                    form['title'] as String,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                if (_step > 1) Text('Step $_step'),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed:
                        _busy ||
                            !formFields(
                              form,
                            ).any((field) => field['type'] != 'file')
                        ? null
                        : _draft,
                    child: const Text('Draft field values'),
                  ),
                ),
                const SizedBox(height: 18),
                if (missing.isNotEmpty) ...[
                  Text(
                    'Xpozio needs your input for ${missing.map((field) => field['label']).join(', ')}.',
                    style: TextStyle(color: context.palette.amber),
                  ),
                  const SizedBox(height: 10),
                ],
                for (final field in formFields(form)) ...[
                  _field(field),
                  const SizedBox(height: 10),
                ],
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton(
                    onPressed: _busy ? null : _review,
                    child: Text(
                      form['next'] == true
                          ? 'Review or continue'
                          : 'Review submission',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _field(Json field) {
    final id = field['id'] as int;
    final key = ValueKey((_editorRevision, id));
    final label = field['label'] as String;
    final decoration = InputDecoration(
      labelText: field['required'] == true ? '$label (required)' : label,
    );
    if (field['type'] == 'file') {
      final chosen = _attachments[id] ?? const <FormAttachment>[];
      final attached = (field['attached'] as List).map(object);
      return InputDecorator(
        decoration: decoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final file in chosen)
              Text(_fileLabel(file.name, file.bytes.length)),
            if (chosen.isEmpty)
              for (final file in attached)
                Text(_fileLabel(file['name'] as String, file['size'] as int)),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _chooseFiles(field),
                  icon: const Icon(Icons.attach_file, size: 16),
                  label: Text(
                    field['multiple'] == true ? 'Choose files' : 'Choose file',
                  ),
                ),
                if (chosen.isNotEmpty)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _attachments.remove(id)),
                    child: const Text('Remove selection'),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    if (field['options'] case final List options) {
      return DropdownButtonFormField<String>(
        key: key,
        initialValue: _values[id],
        isExpanded: true,
        decoration: decoration,
        items: options
            .map(object)
            .map(
              (option) => DropdownMenuItem(
                value: option['value'] as String,
                child: Text(option['label'] as String),
              ),
            )
            .toList(),
        onChanged: _busy
            ? null
            : (value) => setState(() => _values[id] = value!),
      );
    }
    return TextFormField(
      key: key,
      enabled: !_busy,
      initialValue: _values[id],
      maxLines: field['type'] == 'textarea' ? 4 : 1,
      onChanged: (value) => setState(() => _values[id] = value),
      decoration: decoration,
    );
  }
}

String _fileLabel(String name, int size) => '$name ($size bytes)';

class _SubmissionDialog extends StatefulWidget {
  const _SubmissionDialog({required this.review, required this.submit});
  final Json review;
  final Future<Json> Function() submit;

  @override
  State<_SubmissionDialog> createState() => _SubmissionDialogState();
}

class _SubmissionDialogState extends State<_SubmissionDialog> {
  bool _sending = false;
  String? _error;

  Future<void> _confirm() async {
    if (_sending || _error != null) return;
    setState(() => _sending = true);
    try {
      final result = await widget.submit();
      if (mounted) Navigator.pop(context, (result: result, error: null));
    } catch (error) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = readableError(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final actionLabel = widget.review['submitLabel'];
    final method = widget.review['method'];
    final destination = widget.review['action'];
    final files = (widget.review['files'] as List? ?? const [])
        .map(object)
        .toList();
    final kind = widget.review['kind'];
    final external = widget.review['external'] == true;
    final description = external
        ? ('Confirm upload to another service', 'Upload to this service')
        : switch ((kind, files.isNotEmpty)) {
            ('upload', _) => ('Confirm file upload', 'Upload selected files'),
            ('continue', true) => (
              'Confirm upload to continue',
              'Upload and continue',
            ),
            ('continue', false) => (
              'Confirm request to continue',
              'Send and continue',
            ),
            (_, true) => ('Confirm upload and submission', 'Upload and submit'),
            _ => ('Confirm one form submission', 'Submit this form'),
          };
    return PopScope(
      canPop: !_sending && _error == null,
      child: AlertDialog(
        title: Text(description.$1),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText('$method $destination'),
                if (external) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'The reviewed files will go to a separate service.',
                  ),
                  if (widget.review['signed'] == true)
                    const Text(
                      'The site supplied a temporary upload authorization.',
                    ),
                ],
                const SizedBox(height: 8),
                Text('Website action · $actionLabel'),
                const SizedBox(height: 14),
                for (final file in files) ...[
                  Text(
                    file['label'] as String,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  SelectableText(
                    _fileLabel(file['name'] as String, file['size'] as int),
                  ),
                  const SizedBox(height: 9),
                ],
                for (final field in [
                  ...formFields(widget.review),
                  if (widget.review['button'] case final Map button)
                    object(button),
                ]) ...[
                  Text(
                    field['label'] as String,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  SelectableText(
                    field['value'] == '' ? '(blank)' : field['value'] as String,
                  ),
                  const SizedBox(height: 9),
                ],
                if (_sending) const LinearProgressIndicator(),
                if (_error case final String error)
                  Text(error, style: TextStyle(color: context.palette.amber)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _sending
                ? null
                : () => Navigator.pop(
                    context,
                    _error == null ? null : (result: null, error: _error),
                  ),
            child: Text(_error == null ? 'Cancel' : 'Close'),
          ),
          FilledButton(
            onPressed: _sending || _error != null ? null : _confirm,
            child: Text(description.$2),
          ),
        ],
      ),
    );
  }
}
