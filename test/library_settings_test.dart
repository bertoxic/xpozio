import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/src/core/providers.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/types.dart';
import 'package:xpozio/src/ui/console.dart';
import 'package:xpozio/src/ui/controller.dart';
import 'package:xpozio/src/ui/design.dart';
import 'package:xpozio/src/ui/pages/library_pages.dart';
import 'package:xpozio/src/ui/pages/system_pages.dart';

void main() {
  testWidgets('Overview applies a chat model choice to the submitted run', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'xpozio-overview-model-',
    );
    final store = Store.open(directory: directory);
    store.saveProvider(
      const ProviderConfig(
        kind: ProviderKind.compatible,
        endpoint: 'https://example.com',
        model: 'workspace-chat',
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: workspaceTheme(const WorkspacePalette.forest()),
        home: Console(
          store: store,
          appearance: WorkspaceAppearance.forest,
          onAppearance: (_) {},
        ),
      ),
    );
    final control = tester
        .widgetList<AnimatedBuilder>(find.byType(AnimatedBuilder))
        .map((builder) => builder.listenable)
        .whereType<Controller>()
        .single;
    control.models = const [
      ModelInfo(id: 'run-chat'),
      ModelInfo(id: 'search-model', capabilities: {'embedding'}),
    ];
    control.update();
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).first,
      'Draft a short meeting reminder.',
    );
    final picker = find.byTooltip('Choose run model');
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('search-model'), findsNothing);
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is CheckedPopupMenuItem && widget.value == 'run-chat',
      ),
    );
    await tester.pumpAndSettle();
    final start = find.widgetWithText(FilledButton, 'Start run');
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Share and run'));
    await tester.pumpAndSettle();
    expect(store.runs().single.spec.provider.model, 'run-chat');
    expect(store.provider.model, 'workspace-chat');
  });

  testWidgets('Models exposes and saves the worker fallback switch', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('xpozio-model-ui-');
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
    final control = Controller(store);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      directory.deleteSync(recursive: true);
    });
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: control,
                builder: (_, _) =>
                    ModelsPage(control: control, message: (_) {}),
              ),
            ),
          ),
        ),
      );
      final toggle = find.widgetWithText(
        SwitchListTile,
        'Allow worker model fallback',
      );
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(store.workerModelFallbackEnabled, isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(store.workerModelFallbackEnabled, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      control.dispose();
      await tester.pump();
    }
  });

  testWidgets('Ollama provider dialog validates and saves context tokens', (
    tester,
  ) async {
    ProviderConfig? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await configureModelProvider(
                  context,
                  const ProviderConfig(),
                );
              },
              child: const Text('Configure'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Configure'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Context window (tokens)');
    await tester.enterText(field, '0');
    await tester.tap(find.text('Save and connect'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a positive whole number.'), findsOneWidget);
    await tester.enterText(field, '32768');
    await tester.tap(find.text('Save and connect'));
    await tester.pumpAndSettle();
    expect(selected?.contextTokens, 32768);
  });

  testWidgets('Sources supports filtered batch and individual deletion', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('xpozio-library-ui-');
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
    final control = Controller(store);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      directory.deleteSync(recursive: true);
    });
    try {
      for (final title in ['Docs A', 'Docs B', 'Notes']) {
        store.addSource(
          title: title,
          origin: 'Fixture',
          kind: 'text',
          content: title,
        );
      }
      control.update();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: control,
                builder: (_, _) =>
                    SourcesPage(control: control, message: (_) {}),
              ),
            ),
          ),
        ),
      );
      final filter = find.byType(TextField);
      await tester.enterText(filter, 'docs');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all shown'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete selected (2)'));
      await tester.pumpAndSettle();
      expect(find.text('Delete 2 sources?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(store.sources(), hasLength(3));
      await tester.tap(find.text('Delete selected (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete', findRichText: true).last);
      await tester.pumpAndSettle();
      expect(store.sources().map((source) => source.title), ['Notes']);

      await tester.enterText(filter, '');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete source'));
      await tester.pumpAndSettle();
      expect(find.text('Delete source?'), findsOneWidget);
      await tester.tap(find.text('Delete', findRichText: true).last);
      await tester.pumpAndSettle();
      expect(store.sources(), isEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      control.dispose();
      await tester.pump();
    }
  });
}
