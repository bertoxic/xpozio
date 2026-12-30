import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/src/core/calculator.dart';
import 'package:xpozio/src/core/providers.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/task_route.dart';
import 'package:xpozio/src/core/tools.dart';
import 'package:xpozio/src/core/transport.dart';
import 'package:xpozio/src/core/types.dart';
import 'package:xpozio/src/core/workspace_apps.dart';
import 'package:xpozio/src/ui/console.dart';
import 'package:xpozio/src/ui/design.dart';

void main() {
  test('Calculator accepts exact decimals and rejects invalid division', () {
    expect(calculate('0.1', CalculationOperation.add, '.2'), '0.3');
    expect(calculate('-0.25', CalculationOperation.multiply, '-2'), '0.5');
    expect(calculate('0.1', CalculationOperation.subtract, '+0.5'), '-0.4');
    expect(
      calculate('2', CalculationOperation.divide, '3'),
      '0.6666666666666667',
    );
    expect(
      calculate('1', CalculationOperation.divide, '100000000000000000'),
      '0.00000000000000001',
    );
    expect(
      calculate('2', CalculationOperation.divide, '300000000000000000'),
      '0.000000000000000006666666666666667',
    );
    expect(
      () => calculate('1', CalculationOperation.divide, '-0.00'),
      throwsFormatException,
    );
    expect(
      () => calculate('2e1', CalculationOperation.add, '3'),
      throwsFormatException,
    );
  });

  test('Workspace requests route to the built-in utilities', () {
    TaskRoute route(String objective) =>
        inferTaskRoute(objective, windows: false, hasSources: false);
    expect(route('Open Calculator').openUtility, BuiltInUtility.calculator);
    expect(
      route('Open the built-in Painter').openUtility,
      BuiltInUtility.paint,
    );
    expect(route('Multiply 12 by 3').calculator, isTrue);
    expect(route('Draw a circle in Paint').paint, isTrue);
    expect(
      inferTaskRoute(
        'Open Microsoft Paint',
        windows: true,
        hasSources: false,
      ).launchApp,
      WindowsApp.paint,
    );
  });

  testWidgets('A generated bitmap can be decoded and reopened in Paint', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-tools-image-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final workspace = WorkspaceApps(directory, '0123456789abcdef01234567');
      final arguments = {
        'width': 32,
        'height': 32,
        'background': '#ff0000',
        'shapes': [
          {
            'type': 'rectangle',
            'x': 0,
            'y': 0,
            'width': 8,
            'height': 8,
            'color': '#0000ff',
          },
        ],
      };
      final path = await workspace.paint(arguments, StopSignal());
      expect(path, '${WorkspaceApps.outputFolder}/${workspace.imageName}');
      expect(await workspace.paint(arguments, StopSignal()), path);
      final codec = await ui.instantiateImageCodec(
        await workspace.readPaintImage(),
      );
      final image = (await codec.getNextFrame()).image;
      final bytes = (await image.toByteData())!.buffer.asUint8List();
      expect(image.width, 32);
      expect(image.height, 32);
      expect(bytes.take(4), [0, 0, 255, 255]);
      expect(bytes.skip((31 * 32 + 31) * 4).take(4), [255, 0, 0, 255]);
      image.dispose();
      codec.dispose();
    });
  });

  test(
    'Model context overrides and earlier calculator checkpoints survive persistence',
    () {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-tools-store-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      const provider = ProviderConfig(model: 'first');
      final id = store.enqueue(
        const RunSpec(
          objective: 'Calculate 1 + 2',
          sourceIds: [],
          output: OutputKind.answer,
          provider: provider,
          calculator: true,
        ),
      );
      store.saveProvider(
        const ProviderConfig(
          model: 'second',
          contextTokens: 16384,
          modelContextTokens: {'first': 65536, 'third': 32768},
        ),
      );
      final run = store.syncWorkerContext(store.run(id)!);
      final configured = OllamaProvider(run.spec.provider);
      expect(run.spec.provider.model, 'first');
      expect(configured.contextFor(const ModelInfo(id: 'first')), 65536);
      expect(
        configured.contextFor(const ModelInfo(id: 'first', context: 32768)),
        32768,
      );
      expect(configured.contextFor(const ModelInfo(id: 'second')), 16384);
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'legacy-calculation',
        title: 'Used Windows Calculator',
        detail: '',
        result: {
          'action': legacyCalculatorAction,
          'untrusted_result': {'text': '1 + 2 = 3'},
        },
      );
      expect(Gateway(store).observedCalculation(id), isTrue);
    },
  );

  testWidgets(
    'The Tools sidebar entry holds both utilities and retains their state',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-tools-navigation-',
      );
      final store = Store.open(directory: directory);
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
      await tester.tap(find.byTooltip('Tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Calculator'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '5');
      await tester.enterText(find.byType(TextField).at(1), '7');
      await tester.tap(find.widgetWithText(FilledButton, 'Calculate'));
      await tester.pumpAndSettle();
      expect(find.text('12'), findsOneWidget);
      await tester.tap(find.byTooltip('Tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paint'));
      await tester.pumpAndSettle();
      final canvas = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.size == const Size(960, 600),
      );
      await tester.ensureVisible(canvas);
      await tester.dragFrom(tester.getCenter(canvas), const Offset(55, 12));
      await tester.pumpAndSettle();
      Finder button(String tooltip) => find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == tooltip,
      );
      expect(tester.widget<IconButton>(button('Undo')).onPressed, isNotNull);
      await tester.ensureVisible(button('Undo'));
      await tester.tap(button('Undo'));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(button('Redo')).onPressed, isNotNull);
      await tester.tap(find.byTooltip('Tools'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Calculator'));
      await tester.pumpAndSettle();
      expect(find.text('12'), findsOneWidget);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Models'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Change'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('32K'));
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(store.provider.contextTokens, 32768);
    },
  );
}
