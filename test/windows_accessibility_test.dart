import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/main.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/types.dart';

void main() {
  testWidgets('Windows controls keep accessible names without hover overlays', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final semantics = tester.ensureSemantics();
    final workspace = Directory.systemTemp.createTempSync('xpozio-windows-ui-');
    Store.open(directory: workspace)
      ..saveProvider(
        const ProviderConfig(
          kind: ProviderKind.compatible,
          endpoint: 'https://example.com',
        ),
      )
      ..close();
    const channel = MethodChannel('xpozio/windows');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);

    try {
      await tester.binding.setSurfaceSize(const Size(800, 1020));
      await tester.pumpWidget(MyApp(workspace: workspace.path));
      await tester.pumpAndSettle();

      final tools = find.bySemanticsLabel('Tools');
      final settings = find.bySemanticsLabel('Settings');
      expect(tools, findsOneWidget);
      expect(settings, findsOneWidget);
      expect(TooltipVisibility.of(tester.element(tools)), isFalse);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(tools));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Tools'), findsNothing);
      expect(find.byTooltip('Tools'), findsNothing);

      await mouse.moveTo(tester.getCenter(settings));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Settings'), findsNothing);
      expect(find.byTooltip('Settings'), findsNothing);

      await tester.tap(tools);
      await tester.pumpAndSettle();
      expect(find.text('Calculator'), findsOneWidget);

      await tester.binding.setSurfaceSize(const Size(1160, 1020));
      await tester.pumpAndSettle();
      await mouse.removePointer();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(MyApp(workspace: workspace.path, safeMode: true));
      await tester.pumpAndSettle();
      expect(find.text('Calculator'), findsOneWidget);
      expect(find.bySemanticsLabel('Calculator'), findsNothing);
      await tester.tap(find.text('Calculator'));
      await tester.pumpAndSettle();
      expect(find.text('Calculate'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.binding.setSurfaceSize(null);
      messenger.setMockMethodCallHandler(channel, null);
      workspace.deleteSync(recursive: true);
      semantics.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
