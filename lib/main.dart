import 'dart:io';

import 'package:flutter/material.dart';

import 'src/core/store.dart';
import 'src/ui/console.dart';
import 'src/ui/design.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final workspaceIndex = args.indexOf('--workspace');
  final workspace = workspaceIndex >= 0 && workspaceIndex + 1 < args.length
      ? args[workspaceIndex + 1]
      : null;
  runApp(
    MyApp(
      workspace: workspace,
      safeMode: Platform.isWindows && args.contains('--safe-mode'),
    ),
  );
}

class MyApp extends StatefulWidget {
  const MyApp({super.key, this.workspace, this.safeMode = false});

  final String? workspace;
  final bool safeMode;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  Store? _store;
  String? _issue;
  WorkspaceAppearance _appearance = WorkspaceAppearance.forest;

  @override
  void initState() {
    super.initState();
    try {
      final path = widget.workspace;
      _store = Store.open(directory: path == null ? null : Directory(path));
      _appearance =
          WorkspaceAppearance.values
              .where((item) => item.name == _store?.appearance)
              .firstOrNull ??
          WorkspaceAppearance.forest;
    } catch (_) {
      _issue =
          'The workspace could not be opened. Close any other Xpozio window '
          'and check access to the application data folder.';
    }
  }

  void _changeAppearance(WorkspaceAppearance value) {
    if (value == _appearance) return;
    _store?.setAppearance(value.name);
    setState(() => _appearance = value);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Xpozio',
    debugShowCheckedModeBanner: false,
    builder: (context, child) => ExcludeSemantics(
      excluding: widget.safeMode,
      child: TooltipVisibility(
        visible: showTooltipOverlays,
        child: child ?? const SizedBox.shrink(),
      ),
    ),
    theme: workspaceTheme(_appearance.palette),
    darkTheme: _appearance == WorkspaceAppearance.system
        ? workspaceTheme(const WorkspacePalette.forest())
        : null,
    themeMode: _appearance == WorkspaceAppearance.system
        ? ThemeMode.system
        : ThemeMode.light,
    themeAnimationDuration: Duration.zero,
    home: _store == null
        ? Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Text(_issue ?? 'Workspace unavailable.'),
              ),
            ),
          )
        : Console(
            store: _store!,
            appearance: _appearance,
            onAppearance: _changeAppearance,
          ),
  );
}
