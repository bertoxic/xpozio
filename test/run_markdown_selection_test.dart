import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
// The save-dialog fake implements the file_selector plugin's test seam.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/src/core/draft_note.dart';
import 'package:xpozio/src/core/report_export.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/types.dart';
import 'package:xpozio/src/ui/controller.dart';
import 'package:xpozio/src/ui/report_reader.dart';
import 'package:xpozio/src/ui/pages/runs_page.dart';

void main() {
  const answer =
      '# Maple survey\n\n- **Finding** The survey counted 17 maple trees.\n\n[Survey](https://example.com)';
  test('generated Markdown has valid PDF, Word and Markdown exports', () async {
    const title = 'Maple survey';
    final pdf = await exportReport(ReportFormat.pdf, title, answer);
    expect(ascii.decode(pdf.take(5).toList()), '%PDF-');

    final word = await exportReport(ReportFormat.word, title, answer);
    final document = ZipDecoder()
        .decodeBytes(word)
        .findFile('word/document.xml')!;
    expect(utf8.decode(document.content), contains('17 maple trees'));

    final markdown = await exportReport(ReportFormat.markdown, title, answer);
    expect(utf8.decode(markdown), answer);
  });

  testWidgets(
    'draft refinement runs after closing the reader and leaving Runs',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-refinement-ui-',
      );
      final store = Store.open(directory: directory);
      const provider = ProviderConfig(
        kind: ProviderKind.compatible,
        endpoint: 'https://example.com',
        model: 'draft-model',
      );
      store.saveProvider(provider);
      final id = store.enqueue(
        const RunSpec(
          objective: 'Write the count from the survey.',
          sourceIds: [],
          output: OutputKind.markdown,
          provider: provider,
          share: true,
        ),
      );
      store.transition(id, RunStatus.paused, 'Paused');
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'draft',
        title: 'Working draft updated',
        detail: '',
        result: {
          'action': 'update_draft',
          'untrusted_result': {
            'title': 'Maple survey',
            'body': answer,
            'source_ids': <String>[],
          },
        },
      );
      final reply = Completer<RefinedDraft>();
      var generationCount = 0;
      String? receivedInstruction;
      final controller = Controller(
        store,
        generateDraftNote:
            ({
              required draft,
              required instruction,
              required config,
              required signal,
              availableBytes,
            }) {
              generationCount++;
              receivedInstruction = instruction;
              return reply.future;
            },
      );
      final onRuns = ValueNotifier(true);
      addTearDown(() => directory.deleteSync(recursive: true));
      try {
        await tester.binding.setSurfaceSize(const Size(1400, 1000));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([controller, onRuns]),
                builder: (_, _) => onRuns.value
                    ? SingleChildScrollView(
                        child: RunsPage(
                          control: controller,
                          selected: id,
                          onSelect: (_) {},
                          onReuse: (_) {},
                          onOpenApplication: (_, _) {},
                          onOpenPaint: (_) {},
                          onNew: () => onRuns.value = false,
                          message: (_) {},
                        ),
                      )
                    : TextButton(
                        onPressed: () => onRuns.value = true,
                        child: const Text('Return to Runs'),
                      ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('View draft'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('Refine into note'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField).last,
          'Keep the source link.',
        );
        expect(generationCount, 0);
        await tester.tap(find.text('Share and generate'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(Dialog), findsNothing);
        expect(find.text('Refining draft in the background…'), findsOneWidget);
        expect(find.text('Refine into note'), findsOneWidget);
        expect(generationCount, 1);
        expect(receivedInstruction, 'Keep the source link.');

        await tester.tap(find.text('New objective'));
        await tester.pumpAndSettle();
        expect(find.text('Return to Runs'), findsOneWidget);
        reply.complete((
          title: 'Refined survey',
          content: answer,
          retainedSections: 0,
          reviewIssue: null,
        ));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        expect(controller.notice?.runId, id);
        expect(store.memories(), isEmpty);

        await tester.tap(find.text('Return to Runs'));
        await tester.pumpAndSettle();
        expect(find.text('Refine into note'), findsOneWidget);
        await tester.tap(find.text('Review note'));
        await tester.pumpAndSettle();
        final reader = find.byType(ReportReader);
        final markdown = find.descendant(
          of: reader,
          matching: find.byType(MarkdownBody),
        );
        expect(
          tester.widget<MarkdownBody>(markdown).data,
          contains('**Finding**'),
        );
        expect(find.byKey(const ValueKey('refined-note-title')), findsNothing);
        expect(
          find.descendant(of: reader, matching: find.text('Refine into note')),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Edit note'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('refined-note-title')),
          'Edited survey note',
        );
        const edited = '## Findings\n\n- The crew counted **17 trees**.';
        await tester.enterText(
          find.byKey(const ValueKey('refined-note-content')),
          edited,
        );
        await tester.tap(find.byTooltip('Preview note'));
        await tester.pumpAndSettle();
        expect(tester.widget<MarkdownBody>(markdown).data, edited);
        await tester.tap(find.text('Save to Memory'));
        await tester.pumpAndSettle();
        expect(store.memories().single['title'], 'Edited survey note');
        expect(store.memories().single['content'], edited);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        onRuns.dispose();
        await tester.pump();
        await tester.binding.setSurfaceSize(null);
      }
    },
  );

  testWidgets('working Markdown can update, reflow and switch runs', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('xpozio-markdown-');
    final store = Store.open(directory: directory);
    store.saveProvider(
      const ProviderConfig(
        kind: ProviderKind.compatible,
        endpoint: 'https://example.com',
      ),
    );
    const channel = MethodChannel('xpozio/windows');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    String? copied;
    VoidCallback? disposeSemantics;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      directory.deleteSync(recursive: true);
    });

    String createRun(
      String objective, {
      OutputKind output = OutputKind.markdown,
    }) {
      final id = store.enqueue(
        RunSpec(
          objective: objective,
          sourceIds: [],
          output: output,
          provider: const ProviderConfig(),
          webDisabled: true,
        ),
      );
      store.transition(id, RunStatus.paused, 'Paused');
      return id;
    }

    void checkpoint(String id, int step, String content) {
      store.checkpoint(
        id: id,
        step: step,
        fingerprint: 'draft-$step',
        title: 'Working draft updated',
        detail: '**Research revised**',
        result: {
          'action': 'update_draft',
          'untrusted_result': {
            'title': 'Park survey',
            'body':
                '# Park survey\n\n$content\n\n[Source](https://example.com)',
            'source_ids': [],
          },
        },
      );
    }

    final first = createRun('Survey oak trees');
    final second = createRun('Survey maple trees', output: OutputKind.answer);
    checkpoint(first, 1, 'The survey counted 34 oak trees.');
    checkpoint(second, 1, 'The survey counted 17 maple trees.');
    final controller = Controller(store);
    final selected = ValueNotifier(first);
    try {
      await tester.binding.setSurfaceSize(const Size(1400, 1050));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: Listenable.merge([controller, selected]),
                builder: (_, _) => RunsPage(
                  control: controller,
                  selected: selected.value,
                  onSelect: (id) => selected.value = id,
                  onReuse: (_) {},
                  onOpenApplication: (_, _) {},
                  onOpenPaint: (_) {},
                  onNew: () {},
                  message: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final firstPreview = find.byKey(
        PageStorageKey('deliverable-preview-$first'),
      );
      final firstMarkdown = find.descendant(
        of: firstPreview,
        matching: find.byType(MarkdownBody),
      );
      expect(
        tester.widget<MarkdownBody>(firstMarkdown).data,
        contains('34 oak trees'),
      );

      await tester.tap(
        find.text('The survey counted 34 oak trees.', findRichText: true),
      );
      await tester.pump();
      checkpoint(first, 2, 'The survey counted 35 oak trees after a recount.');
      controller.update();
      await tester.pumpAndSettle();
      expect(
        tester.widget<MarkdownBody>(firstMarkdown).data,
        contains('35 oak trees'),
      );
      for (final width in [980.0, 760.0, 1400.0]) {
        await tester.binding.setSurfaceSize(Size(width, 1050));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      final previewRegion = find.descendant(
        of: firstPreview,
        matching: find.byType(SelectableRegion),
      );
      final region = tester.state<SelectableRegionState>(previewRegion);
      region.selectAll(SelectionChangedCause.keyboard);
      Actions.invoke(
        tester.element(firstMarkdown),
        CopySelectionTextIntent.copy,
      );
      await tester.pumpAndSettle();
      expect(copied, contains('35 oak trees'));

      await tester.tap(find.text('View draft'));
      await tester.pumpAndSettle();
      final reader = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(MarkdownBody),
      );
      expect(
        tester.widget<MarkdownBody>(reader).data,
        contains('35 oak trees'),
      );
      checkpoint(first, 3, 'The recount was independently confirmed.');
      controller.update();
      await tester.pumpAndSettle();
      expect(
        tester.widget<MarkdownBody>(reader).data,
        contains('independently confirmed'),
      );
      final refine = find.descendant(
        of: find.byType(Dialog),
        matching: find.text('Refine into note'),
      );
      await tester.tap(refine);
      await tester.pumpAndSettle();
      expect(find.text('Editing instructions (optional)'), findsOneWidget);
      expect(find.text('Generate note'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(store.memories(), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Close report'));
      await tester.pumpAndSettle();

      Finder liveSession(String id) =>
          find.byKey(PageStorageKey('live-session-$id'));
      Finder timeline(String id) => find.byKey(ValueKey(id));
      Finder within(Finder panel, String text) => find.descendant(
        of: panel,
        matching: find.text(text, findRichText: true),
      );

      const liveFinding = 'A new survey identified six more trees.';
      const findingSummary =
          'A finding was recorded from a source read during the run.';
      controller.agent.activeId = first;
      store.event(first, 'finding', 'Findings recorded', '**$liveFinding**');
      controller.update();
      await tester.pumpAndSettle();
      expect(within(liveSession(first), liveFinding), findsOneWidget);
      expect(within(timeline(first), findingSummary), findsOneWidget);
      controller.agent.activeId = null;
      controller.update();
      await tester.pumpAndSettle();
      expect(within(liveSession(first), liveFinding), findsNothing);
      expect(within(liveSession(first), findingSummary), findsOneWidget);

      selected.value = second;
      await tester.pumpAndSettle();
      expect(
        find.text('The survey counted 17 maple trees.', findRichText: true),
        findsOneWidget,
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      disposeSemantics = tester.ensureSemantics().dispose;
      store.complete(second, answer, 'The saved survey was reviewed.');
      controller.update();
      await tester.pumpAndSettle();
      final answerMarkdown = find.descendant(
        of: find.byKey(ValueKey('run-summary-$second')),
        matching: find.byType(MarkdownBody),
      );
      expect(tester.widget<MarkdownBody>(answerMarkdown).data, answer);
      expect(find.text('Maple survey', findRichText: true), findsOneWidget);
      const completion = 'The result is ready to read.';
      expect(within(liveSession(second), completion), findsOneWidget);
      expect(within(timeline(second), completion), findsOneWidget);
      expect(store.previousAnswer(second), answer);
      expect(
        find.bySemanticsLabel(
          'Maple survey\n\n• Finding The survey counted 17 maple trees.\n\nSurvey',
        ),
        findsOneWidget,
      );
      for (final width in [760.0, 1180.0, 1400.0]) {
        await tester.binding.setSurfaceSize(Size(width, 1050));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      final originalDialog = FileSelectorPlatform.instance;
      final dialog = _ExportSaveDialog();
      FileSelectorPlatform.instance = dialog;
      addTearDown(() => FileSelectorPlatform.instance = originalDialog);
      for (final (label, extension) in [
        ('PDF', 'pdf'),
        ('Word', 'docx'),
        ('Markdown', 'md'),
      ]) {
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('$label (.$extension)'));
        await tester.pumpAndSettle();
        expect(dialog.filters?.single.extensions, [extension]);
        expect(dialog.suggestedName, 'maple-survey.$extension');
      }
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.binding.setSurfaceSize(null);
      selected.dispose();
      controller.dispose();
      await tester.pump();
      disposeSemantics?.call();
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

class _ExportSaveDialog extends FileSelectorPlatform {
  List<XTypeGroup>? filters;
  String? suggestedName;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    filters = acceptedTypeGroups;
    suggestedName = options.suggestedName;
    return null;
  }
}
