import 'package:flutter/material.dart';

import '../design.dart';

class AppearancePage extends StatelessWidget {
  const AppearancePage({
    super.key,
    required this.selected,
    required this.onSelect,
  });

  final WorkspaceAppearance selected;
  final ValueChanged<WorkspaceAppearance> onSelect;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PageTitle('Appearance', 'Choose a theme for your workspace.'),
      const SizedBox(height: 20),
      Wrap(
        spacing: 14,
        runSpacing: 14,
        children: [
          for (final appearance in WorkspaceAppearance.values)
            _ThemeCard(
              appearance: appearance,
              selected: appearance == selected,
              onTap: () => onSelect(appearance),
            ),
        ],
      ),
    ],
  );
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.appearance,
    required this.selected,
    required this.onTap,
  });

  final WorkspaceAppearance appearance;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = appearance.palette;
    final colors = context.palette;
    return Semantics(
      selected: selected,
      child: SizedBox(
        width: 210,
        child: Material(
          color: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? colors.accent : colors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    height: 64,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      color: theme.canvas,
                      border: Border.all(color: theme.border),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 27,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(4),
                            color: appearance == WorkspaceAppearance.system
                                ? const WorkspacePalette.forest().rail
                                : theme.rail,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(4),
                              color: theme.surface,
                            ),
                            child: Container(
                              width: 33,
                              height: 11,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(4),
                                color: theme.accent,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 11),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          appearance.label,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      if (selected)
                        Icon(
                          Icons.check_circle,
                          color: colors.accent,
                          size: 17,
                        ),
                    ],
                  ),
                  Text(switch (appearance) {
                    WorkspaceAppearance.system => 'Follow Windows appearance',
                    WorkspaceAppearance.light => 'Light with green accents',
                    WorkspaceAppearance.sand => 'Warm light colors',
                    WorkspaceAppearance.forest => 'Dark with green accents',
                    WorkspaceAppearance.slate => 'Dark with blue accents',
                  }, style: TextStyle(color: colors.muted, fontSize: 12)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
