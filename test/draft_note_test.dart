import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/src/core/draft_note.dart';
import 'package:xpozio/src/core/draft_structure.dart';
import 'package:xpozio/src/core/report_markdown.dart';
import 'package:xpozio/src/core/runtime.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/transport.dart';
import 'package:xpozio/src/core/types.dart';

void main() {
  test(
    'cleanup renumbers only Markdown structure and keeps distinct evidence',
    () {
      const before = '''
## 20. Northern plots

The crew counted 84 trees.

The crew counted 84 trees.

## 21. Southern plots

1. Check the valves.
7. Check the valves.
18. Check the drainage.

## 18. Northern plots

The crew counted 84 trees.

The crew counted 84 trees.

## 18. Northern plots

The second crew counted 85 trees. [Protocol](https://example.com/protocol)

```
## 18. Test heading
7. Test marker
```
''';
      final result = normalizeDraftStructure(before);
      expect(
        RegExp(r'^## .+$', multiLine: true).allMatches(result).map((m) => m[0]),
        [
          '## 1. Northern plots',
          '## 2. Southern plots',
          '## 3. Northern plots',
          '## 18. Test heading',
        ],
      );
      expect('The crew counted 84 trees.'.allMatches(result), hasLength(1));
      expect('Check the valves.'.allMatches(result), hasLength(1));
      expect(result, contains('1. Check the valves.\n2. Check the drainage.'));
      expect(
        result,
        contains('85 trees. [Protocol](https://example.com/protocol)'),
      );
      expect(result, contains('```\n## 18. Test heading\n7. Test marker\n```'));
      final previousNumbering = result.replaceFirst('## 1.', '## 20.');
      expect(preservesDraftDetail(previousNumbering, result), isTrue);
      expect(
        preservesDraftDetail(
          previousNumbering,
          result.replaceFirst('85 trees', '82 trees'),
        ),
        isFalse,
      );
      expect(normalizeDraftStructure(result), result);
    },
  );

  test(
    'a written note combines paraphrased findings and restores a missing condition',
    () async {
      const url = 'https://example.com/survey';
      final fixture = await _noteProvider(
        (input) => switch (input['phase']) {
          'check_details' => {
            'issue': (input['organized_note'] as String).contains('dry weather')
                ? ''
                : 'The west trail reading only applies in dry weather.',
          },
          'write_note' => {
            'title': 'Park trail observations',
            'content':
                '## Access\n\n- West trail was usable${input['corrections_needed'] == null ? '' : ' in dry weather'}.'
                ' [Survey]($url)\n- The north gate opens at 8 a.m.',
          },
          _ => throw StateError('Unexpected phase'),
        },
      );
      final note = await refineDraftNote(
        draft: Artifact.create(
          'Trail draft',
          '''
## Walking conditions

The west trail remained passable throughout the dry-weather survey. [Trail survey]($url)

## Accessibility recap

Visitors could use the western route during the survey. The observed conditions were dry, which limits the conclusion.

## Park operations

The north gate opens at 8 a.m.
''',
          OutputKind.markdown,
          const [],
        ),
        instruction: 'Group by subject.',
        config: fixture.config,
        signal: StopSignal(),
      );
      expect(fixture.requests.map((entry) => entry['phase']), [
        'write_note',
        'check_details',
        'write_note',
        'check_details',
      ]);
      expect(
        fixture.requests[2]['corrections_needed'],
        contains('dry weather'),
      );
      expect(
        note.content,
        '## Access\n\n- West trail was usable in dry weather. [Survey]($url)\n- The north gate opens at 8 a.m.',
      );
      expect(note.retainedSections, 0);
      expect(note.reviewIssue, isNull);
    },
  );

  test('a long draft groups nonadjacent sections and keeps their distinct data', () async {
    const url = 'https://example.com/south';
    final fixture = await _noteProvider(
      (input) => switch (input['phase']) {
        'outline' => {
          'title': 'Canopy survey',
          'topics': [
            {
              'heading': 'North findings',
              'sections': [1, 1, '3', 99],
            },
          ],
        },
        'check_details' => {'issue': ''},
        'write_topic' when input['topic'] == 'North findings' => {
          'title': 'Canopy survey',
          'content':
              '- Inspectors counted 84 trees in the north, with canopy covering much of the route. The later visit found the drain blocked.',
        },
        'write_topic' => {
          'title': 'Canopy survey',
          'content':
              '- Inspectors counted ${input['corrections_needed'] == null ? '' : '60 '}trees in the south district along the shoreline.',
        },
        _ => throw StateError('Unexpected phase'),
      },
    );
    final note = await refineDraftNote(
      draft: Artifact.create(
        'Survey draft',
        '## 21. Total in the north\n\nThe north survey counted 84 trees. ${'The canopy covered much of the route. ' * 32}'
            '\n\n## South inventory\n\nSouth district counted 60 trees. ${'This district follows the shoreline. ' * 44} [Survey]($url)'
            '\n\n## 18. Return visit\n\nThe northern tally was 84. The drain was blocked on the later visit. ${'Staff checked the trail again. ' * 31}',
        OutputKind.markdown,
        const [],
      ),
      instruction: 'Keep the counts and source links.',
      config: fixture.config.withModel('note-chat'),
      signal: StopSignal(),
    );
    expect(fixture.requests.map((entry) => entry['phase']), [
      'outline',
      'outline',
      'write_topic',
      'check_details',
      'write_topic',
      'write_topic',
      'check_details',
    ]);
    expect(
      fixture.requests.map((entry) => entry['model']),
      everyElement('note-chat'),
    );
    expect(
      fixture.requests.map((entry) => entry['user_instructions']),
      everyElement('Keep the counts and source links.'),
    );
    expect(fixture.requests[1]['sections'], [
      {
        'id': 2,
        'description':
            (fixture.requests.first['sections'] as List)[1]['description'],
      },
    ]);
    final north = fixture.requests[2]['draft_markdown'] as String;
    expect(
      north,
      allOf(
        contains('north survey'),
        contains('The drain was blocked'),
        isNot(contains('shoreline')),
      ),
    );
    expect(fixture.requests[5]['corrections_needed'], contains('60'));
    expect(note.title, 'Canopy survey');
    expect(
      note.content,
      '## North findings\n\n- Inspectors counted 84 trees in the north, with canopy covering much of the route. The later visit found the drain blocked.'
      '\n\n## South inventory\n\n- Inspectors counted 60 trees in the south district along the shoreline.\n\n**Sources**\n\n- [Survey](<$url>)',
    );
    expect(note.retainedSections, 0);
  });

  test(
    'note refinement reports an unchanged model reply as a failure',
    () async {
      final fixture = await _noteProvider(
        (input) => {'title': 'Draft', 'content': input['draft_markdown']},
      );
      await expectLater(
        refineDraftNote(
          draft: const Artifact.create(
            'Draft',
            'We checked the north trail.',
            OutputKind.markdown,
            [],
          ),
          instruction: '',
          config: fixture.config,
          signal: StopSignal(),
        ),
        throwsFormatException,
      );
      expect(fixture.requests.map((entry) => entry['phase']), [
        'write_note',
        'write_note',
        'write_note',
      ]);
    },
  );

  test(
    'an unresolved review suggestion travels with the organized note',
    () async {
      const content =
          '## Scheduling\n\n- Park staff scheduled the second inspection for Friday.';
      final fixture = await _noteProvider(
        (input) => input['phase'] == 'check_details'
            ? {
                'issue':
                    'Check whether the second inspection date is confirmed.',
              }
            : {'title': 'Inspection schedule', 'content': content},
      );
      final note = await refineDraftNote(
        draft: const Artifact.create(
          'Draft',
          'The second inspection is on Friday. Park staff scheduled it.',
          OutputKind.markdown,
          [],
        ),
        instruction: '',
        config: fixture.config,
        signal: StopSignal(),
      );
      expect(note.content, content);
      expect(note.reviewIssue, contains('second inspection date'));
    },
  );

  test(
    'the note review removes an overlapping clause and keeps the new action',
    () async {
      const duplicate =
          '- Visitors could use the west trail, and staff will inspect the gate on Friday.';
      const replacement = '- Staff will inspect the gate on Friday.';
      final fixture = await _noteProvider(
        (input) => input['phase'] == 'check_details'
            ? {
                'issue': 'The west trail being usable is already covered.',
                'match': duplicate,
                'replacement': replacement,
              }
            : {
                'title': 'Trail findings',
                'content':
                    '## Access\n\n- The west trail was open.\n$duplicate\n- The survey covered 84 trees.',
              },
      );
      final note = await refineDraftNote(
        draft: const Artifact.create(
          'Draft',
          'The park was open on the west side. Visitors could use that trail. The survey covered 84 trees. Staff will inspect the gate on Friday.',
          OutputKind.markdown,
          [],
        ),
        instruction: '',
        config: fixture.config,
        signal: StopSignal(),
      );
      expect(
        note.content,
        '## Access\n\n- The west trail was open.\n$replacement\n- The survey covered 84 trees.',
      );
      expect(note.reviewIssue, isNull);
      expect(fixture.requests.map((request) => request['phase']), [
        'write_note',
        'check_details',
      ]);
    },
  );

  test(
    'report publication rejects a summary and copyedits the full draft',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-full-report-',
      );
      final store = Store.open(directory: directory);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      const title = 'Canopy survey';
      const text =
          '## Counts\n\n84 maple trees was countd on the north side. '
          'That count excludes the two blocks that were inaccessible. The field team will revisit both blocks before publishing a total.\n\n'
          '## Next visit\n\nCheck the drainage channel and confirm the sample boundary in the '
          '[survey protocol](https://example.com/protocol).';
      final id = store.enqueue(
        RunSpec(
          objective: 'Write the canopy survey report.',
          sourceIds: const [],
          output: OutputKind.markdown,
          provider: ProviderConfig(
            endpoint: 'http://127.0.0.1:${server.port}',
            model: 'writer',
          ),
          webDisabled: true,
          inferOutput: false,
        ),
      );
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'canopy-draft',
        title: 'Working draft updated',
        detail: title,
        result: {
          'action': 'update_draft',
          'untrusted_result': {
            'title': title,
            'body': '# $title\n\n$text',
            'source_ids': <String>[],
          },
        },
      );
      store.transition(id, RunStatus.paused, 'Paused');
      final completed = Completer<void>();
      final agent = AgentRuntime(
        store,
        onChange: () {
          if (store.run(id)?.status == RunStatus.completed &&
              !completed.isCompleted) {
            completed.complete();
          }
        },
        onNotice: fail,
      );
      addTearDown(() async {
        await agent.close();
        await server.close(force: true);
        store.close();
        directory.deleteSync(recursive: true);
      });
      var workerCalls = 0;
      final polished = <String>[];
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/tags') {
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({
              'models': [
                {'name': 'writer'},
              ],
            }),
          );
        } else {
          final requestBody = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final message = object((requestBody['messages'] as List).last);
          final input = object(jsonDecode(message['content'] as String));
          final Json result;
          if (input['draft_markdown'] case final String body) {
            polished.add(body);
            result = {
              'title': title,
              'content': body.replaceFirst('was countd', 'were counted'),
            };
          } else {
            result = {
              'action': 'save_report',
              'arguments': {
                'title': title,
                'body': ++workerCalls == 1 ? 'A successful survey.' : '',
                'source_ids': [],
                'append': workerCalls > 1,
              },
            };
          }
          response.headers.contentType = ContentType('application', 'x-ndjson');
          response.writeln(
            jsonEncode({
              'message': {'content': jsonEncode(result)},
              'done': true,
            }),
          );
        }
        await response.close();
      });
      agent.sendDirection(
        id,
        'Write the report now using the draft.',
        writeReport: true,
      );
      await completed.future.timeout(const Duration(seconds: 12));
      expect(workerCalls, 2);
      expect(polished, [text]);
      expect(
        store.artifact(id)?.body,
        '# $title\n\n${text.replaceFirst('was countd', 'were counted')}\n',
      );
      expect(
        store
            .events(id)
            .any((event) => event.detail.contains('drops draft details')),
        isTrue,
      );
    },
  );
}

Future<({ProviderConfig config, List<Json> requests})> _noteProvider(
  Json Function(Json) respond,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  final requests = <Json>[];
  server.listen((request) async {
    final response = request.response;
    if (request.uri.path == '/api/tags') {
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode({
          'models': [
            {'name': 'note-chat'},
          ],
        }),
      );
    } else {
      final payload = object(
        jsonDecode(await utf8.decoder.bind(request).join()),
      );
      final message = object((payload['messages'] as List).last);
      final input = object(jsonDecode(message['content'] as String));
      requests.add({...input, 'model': payload['model']});
      response.headers.contentType = ContentType('application', 'x-ndjson');
      response.writeln(
        jsonEncode({
          'message': {'content': jsonEncode(respond(input))},
          'done': true,
        }),
      );
    }
    await response.close();
  });
  return (
    config: ProviderConfig(
      endpoint: 'http://127.0.0.1:${server.port}',
      model: 'note-chat',
      contextTokens: 4096,
    ),
    requests: requests,
  );
}
