import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/types.dart';

bool get isWindowsUi => defaultTargetPlatform == TargetPlatform.windows;

// Flutter's Windows accessibility bridge can crash when a tooltip overlay
// changes the semantics tree (flutter/flutter#175041, #182444).
bool get showTooltipOverlays => !isWindowsUi;

class ControlHint extends StatelessWidget {
  const ControlHint({super.key, required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (message.isEmpty) return child;
    return showTooltipOverlays
        ? Tooltip(message: message, child: child)
        : Semantics(label: message, child: child);
  }
}

class HintIconButton extends StatelessWidget {
  const HintIconButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
    this.isSelected,
    this.selectedIcon,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final Widget icon;
  final bool? isSelected;
  final Widget? selectedIcon;

  @override
  Widget build(BuildContext context) {
    final button = IconButton(
      tooltip: showTooltipOverlays ? tooltip : null,
      onPressed: onPressed,
      icon: icon,
      isSelected: isSelected,
      selectedIcon: selectedIcon,
    );
    return showTooltipOverlays
        ? button
        : Semantics(label: tooltip, child: button);
  }
}

enum WorkspaceAppearance {
  system('System'),
  light('Light'),
  sand('Sand'),
  forest('Forest'),
  slate('Slate');

  const WorkspaceAppearance(this.label);
  final String label;

  WorkspacePalette get palette => switch (this) {
    system || light => const WorkspacePalette.light(),
    sand => const WorkspacePalette.sand(),
    forest => const WorkspacePalette.forest(),
    slate => const WorkspacePalette.slate(),
  };
}

class WorkspacePalette extends ThemeExtension<WorkspacePalette> {
  const WorkspacePalette._(
    this.brightness,
    this.canvas,
    this.surface,
    this.raised,
    this.rail,
    this.border,
    this.ink,
    this.muted,
    this.faded,
    this.accent,
    this.onAccent,
    this.mint,
    this.amber,
    this.red,
  );

  const WorkspacePalette.forest()
    : this._(
        Brightness.dark,
        const Color(0xff101413),
        const Color(0xff181d1b),
        const Color(0xff202724),
        const Color(0xff141917),
        const Color(0xff303b36),
        const Color(0xffedf2ee),
        const Color(0xffa5b2ac),
        const Color(0xff89978f),
        const Color(0xff9bd2b4),
        const Color(0xff102019),
        const Color(0xff78d49b),
        const Color(0xffeabc79),
        const Color(0xfff0a098),
      );

  const WorkspacePalette.light()
    : this._(
        Brightness.light,
        const Color(0xfff2f6f4),
        const Color(0xfffcfefc),
        const Color(0xffeaf1ed),
        const Color(0xffe9f1ed),
        const Color(0xffcbd8d0),
        const Color(0xff192b24),
        const Color(0xff43574d),
        const Color(0xff53675d),
        const Color(0xff176443),
        const Color(0xffffffff),
        const Color(0xff216a3d),
        const Color(0xff7c480d),
        const Color(0xffa63139),
      );

  const WorkspacePalette.sand()
    : this._(
        Brightness.light,
        const Color(0xfff8f1e7),
        const Color(0xfffffaf3),
        const Color(0xfff2e8da),
        const Color(0xffefe4d6),
        const Color(0xffdfcdb7),
        const Color(0xff30261c),
        const Color(0xff62503e),
        const Color(0xff705b46),
        const Color(0xff81491d),
        const Color(0xffffffff),
        const Color(0xff36663c),
        const Color(0xff805009),
        const Color(0xffa03739),
      );

  const WorkspacePalette.slate()
    : this._(
        Brightness.dark,
        const Color(0xff101620),
        const Color(0xff192331),
        const Color(0xff243243),
        const Color(0xff141e2a),
        const Color(0xff35485e),
        const Color(0xfff0f5fb),
        const Color(0xffb4c3d5),
        const Color(0xffa1b2c6),
        const Color(0xff9ac8f6),
        const Color(0xff10263c),
        const Color(0xff87d9b6),
        const Color(0xfff2c281),
        const Color(0xffffaaa9),
      );

  final Brightness brightness;
  final Color canvas, surface, raised, rail, border, ink, muted, faded;
  final Color accent, onAccent, mint, amber, red;

  Color get selected =>
      Color.alphaBlend(accent.withValues(alpha: .15), surface);

  @override
  WorkspacePalette copyWith() => this;

  @override
  WorkspacePalette lerp(WorkspacePalette? other, double t) =>
      other == null || t < .5 ? this : other;
}

extension WorkspaceColors on BuildContext {
  WorkspacePalette get palette =>
      Theme.of(this).extension<WorkspacePalette>() ??
      const WorkspacePalette.forest();
}

ThemeData workspaceTheme(WorkspacePalette palette) {
  final WorkspacePalette(
    :brightness,
    :canvas,
    :surface,
    :raised,
    :border,
    :ink,
    :muted,
    :faded,
    :accent,
    :onAccent,
    :red,
  ) = palette;
  return ThemeData(
    brightness: brightness,
    useMaterial3: true,
    scaffoldBackgroundColor: canvas,
    extensions: [palette],
    colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: brightness)
        .copyWith(
          primary: accent,
          onPrimary: onAccent,
          surface: surface,
          onSurface: ink,
          onSurfaceVariant: muted,
          surfaceContainerLow: surface,
          surfaceContainer: raised,
          surfaceContainerHigh: raised,
          outline: border,
          outlineVariant: border,
          error: red,
        ),
    fontFamily: 'Segoe UI',
    dividerColor: border,
    dividerTheme: DividerThemeData(color: border),
    textTheme: TextTheme(
      headlineLarge: TextStyle(
        fontSize: 33,
        height: 1.15,
        fontWeight: FontWeight.w700,
        letterSpacing: -1.2,
      ),
      headlineMedium: TextStyle(
        fontSize: 28,
        height: 1.17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.7,
      ),
      titleLarge: TextStyle(
        fontSize: 20,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
      titleMedium: TextStyle(
        fontSize: 15,
        height: 1.25,
        fontWeight: FontWeight.w600,
      ),
      bodyMedium: TextStyle(fontSize: 13, height: 1.45),
      bodySmall: TextStyle(fontSize: 12, height: 1.4, color: muted),
      labelLarge: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: canvas,
      hintStyle: TextStyle(color: faded),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: accent),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: accent,
        foregroundColor: onAccent,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(44, 39),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ink,
        side: BorderSide(color: border),
        minimumSize: const Size(44, 39),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(15),
        side: BorderSide(color: border),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: raised,
      contentTextStyle: TextStyle(color: ink),
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 350),
    ),
  );
}

class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(19),
  });
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Material(
    color: context.palette.surface,
    shape: RoundedRectangleBorder(
      side: BorderSide(color: context.palette.border),
      borderRadius: BorderRadius.circular(12),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );
}

class PageTitle extends StatelessWidget {
  const PageTitle(this.title, this.description, {super.key, this.action});
  final String title;
  final String description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    runSpacing: 12,
    spacing: 22,
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.headlineLarge),
          const SizedBox(height: 5),
          Text(
            description,
            style: TextStyle(fontSize: 14, color: context.palette.muted),
          ),
        ],
      ),
      ?action,
    ],
  );
}

class Label extends StatelessWidget {
  const Label(this.text, {super.key, this.color});
  final String text;
  final Color? color;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.2,
      color: color ?? context.palette.faded,
    ),
  );
}

class StatusTag extends StatelessWidget {
  const StatusTag(this.label, this.color, {super.key, this.dot = true});
  final String label;
  final Color color;
  final bool dot;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      color: color.withValues(alpha: 0.1),
      border: Border.all(color: color.withValues(alpha: 0.16)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dot) ...[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
        ],
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

Color statusColor(BuildContext context, RunStatus status) => switch (status) {
  RunStatus.running || RunStatus.queued => context.palette.accent,
  RunStatus.completed || RunStatus.answered => context.palette.mint,
  RunStatus.paused ||
  RunStatus.saved ||
  RunStatus.review ||
  RunStatus.waitingInput => context.palette.amber,
  RunStatus.failed => context.palette.red,
  RunStatus.cancelled => context.palette.muted,
};

String fileSize(int? bytes) {
  if (bytes == null) return '–';
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  return '$bytes B';
}

String timeLabel(BuildContext context, DateTime value) {
  final format = MaterialLocalizations.of(context);
  return format.formatTimeOfDay(TimeOfDay.fromDateTime(value));
}

String dateLabel(BuildContext context, DateTime value) {
  final format = MaterialLocalizations.of(context);
  return '${format.formatShortDate(value)} · ${timeLabel(context, value)}';
}

class EmptyView extends StatelessWidget {
  const EmptyView({
    super.key,
    required this.icon,
    required this.title,
    required this.detail,
    this.action,
  });
  final IconData icon;
  final String title;
  final String detail;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 18),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: context.palette.accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, color: context.palette.accent, size: 21),
        ),
        const SizedBox(height: 10),
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          detail,
          style: TextStyle(color: context.palette.muted),
          textAlign: TextAlign.center,
        ),
        if (action != null) ...[const SizedBox(height: 12), action!],
      ],
    ),
  );
}
