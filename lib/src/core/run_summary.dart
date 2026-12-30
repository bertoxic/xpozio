import 'types.dart';

String buildExecutionSummary(
  RunRecord run,
  List<RunEvent> events,
  Iterable<String> evidence,
) {
  final completed = events.where(
    (event) =>
        event.kind == 'tool' ||
        event.kind == 'browser' && event.title == 'Opened browser',
  );
  final issues = events.where(
    (event) =>
        event.kind == 'error' || event.title == 'Publisher page unavailable',
  );
  final recoveries = events.where(
    (event) =>
        event.title == 'Switched worker model' ||
        event.title == 'Direction picked up' ||
        event.title == 'Reviewer recovery guidance' ||
        event.title == 'Recovery review',
  );
  final verification = events.where((event) => event.kind == 'verify');
  String heading(String label, Iterable<RunEvent> entries) {
    final recent = entries.toList().reversed.take(8);
    return [
      '## $label',
      for (final event in recent)
        '- ${event.title}${event.detail.isEmpty ? '' : ' · ${clip(event.detail.replaceAll(RegExp(r"\s+"), " "), 200)}'}',
    ].join('\n\n');
  }

  return [
    '## Outcome',
    '${run.status.label} · ${run.step} checkpointed actions',
    '**Objective**\n\n${run.spec.objective}',
    if (run.summary.isNotEmpty) run.summary,
    if (completed.isNotEmpty) heading('Recorded actions', completed),
    if (issues.isNotEmpty) heading('Issues', issues),
    if (recoveries.isNotEmpty) heading('Recovery and directions', recoveries),
    if (verification.isNotEmpty) heading('Verification', verification),
    if (evidence.isNotEmpty)
      '## Evidence read\n\n${evidence.map((title) => "- $title").join("\n")}',
  ].join('\n\n');
}
