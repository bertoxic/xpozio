import 'package:flutter/material.dart';

import '../../core/tools.dart';
import '../controller.dart';
import '../design.dart';

class ToolsPage extends StatelessWidget {
  const ToolsPage({super.key, required this.control});

  final Controller control;

  @override
  Widget build(BuildContext context) {
    final disabled = control.store.disabledModelTools;
    final categories = builtInModelTools.map((tool) => tool.category).toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTitle(
          'Model tools',
          'Inspect built-in model tools and control optional actions for this workspace.',
        ),
        const SizedBox(height: 20),
        for (final category in categories) ...[
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(category, style: Theme.of(context).textTheme.titleLarge),
                for (final tool in builtInModelTools.where(
                  (tool) => tool.category == category,
                ))
                  ExpansionTile(
                    key: PageStorageKey('catalog-${tool.id}'),
                    title: Text(tool.id),
                    subtitle: Text(tool.description),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Permission: ${tool.permission}'),
                      Text('Effect: ${tool.contract['effect']}'),
                      if (tool.inputs.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        for (final field in tool.inputs.entries)
                          Text(
                            '${field.key} · ${field.value}${tool.requiredInputs.contains(field.key) ? ' · required' : ''}',
                          ),
                      ],
                      if (tool.canDisable)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Enabled for model actions'),
                          value: !disabled.contains(tool.id),
                          onChanged: (value) {
                            control.store.setModelToolEnabled(tool.id, value);
                            control.update();
                          },
                        ),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
      ],
    );
  }
}
