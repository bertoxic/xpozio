import 'types.dart';

final _placeholder = RegExp(r'\{\{input:([a-z][a-z0-9_]{0,31})\}\}');

List<String> workflowInputs(String objective) => _placeholder
    .allMatches(objective)
    .map((match) => match[1]!)
    .toSet()
    .toList();

void validateWorkflowInputs(String objective) {
  if (objective.replaceAll(_placeholder, '').contains('{{input:')) {
    throw const FormatException(
      'Use a placeholder such as {{input:topic}}. Input names use lowercase letters, numbers, and underscores.',
    );
  }
  if (workflowInputs(objective).length > 6) {
    throw const FormatException('Use up to six distinct workflow inputs.');
  }
}

String bindWorkflowInputs(String objective, Map<String, String> values) {
  validateWorkflowInputs(objective);
  final names = workflowInputs(objective);
  if (names.length != values.length || !names.every(values.containsKey)) {
    throw const FormatException('Provide a value for each workflow input.');
  }
  final checked = {
    for (final name in names) name: requiredText(values, name, max: 240),
  };
  final resolved = objective.replaceAllMapped(
    _placeholder,
    (match) => checked[match[1]]!,
  );
  return requiredText(
    {'objective': resolved},
    'objective',
    max: 3000,
    multiline: true,
  );
}
