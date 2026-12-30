import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/src/core/job_collection.dart';
import 'package:xpozio/src/core/providers.dart';
import 'package:xpozio/src/core/research_draft.dart';
import 'package:xpozio/src/core/runtime.dart';
import 'package:xpozio/src/core/sources.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/task_route.dart';
import 'package:xpozio/src/core/tools.dart';
import 'package:xpozio/src/core/transport.dart';
import 'package:xpozio/src/core/types.dart';
import 'package:xpozio/src/core/web_services.dart';

String _url(int index) => 'https://jobs.lever.co/example/$index';

bool _replyToDraftPolish(HttpResponse response, Json input) {
  if (input['draft_markdown'] case final String draft) {
    response.writeln(
      jsonEncode({
        'message': {
          'content': jsonEncode({
            'title': input['draft_title'],
            'content': draft,
          }),
        },
        'done': true,
        'done_reason': 'stop',
      }),
    );
    return true;
  }
  return false;
}

void main() {
  test('JavaScript browsing is opt-in and is saved in web settings', () {
    expect(WebServices.fromJson({'searxng': ''}).javascriptResearch, isFalse);
    final configured = WebServices.fromJson(
      const WebServices(javascriptResearch: true).toJson(),
    );
    expect(configured.javascriptResearch, isTrue);
  });

  test('a plain request for links is routed to web search', () {
    final search = suggestResearch(
      'I need links to valid developer communities about 20 of them.',
    );
    expect(search!.kind, ResearchKind.web);
    expect(search.input, 'developer communities');
    expect(suggestResearch('Draft a short announcement'), isNull);
  });

  test('a compatible provider forwards SSE text before completion', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final releaseReply = Completer<void>();
    addTearDown(() {
      if (!releaseReply.isCompleted) releaseReply.complete();
      return server.close(force: true);
    });
    bool? requestedStreaming;
    server.listen((request) async {
      final input = object(jsonDecode(await utf8.decoder.bind(request).join()));
      requestedStreaming = input['stream'] as bool?;
      final response = request.response..bufferOutput = false;
      response.headers.contentType = ContentType('text', 'event-stream');
      response.write(
        'data:{"choices":[{"delta":{"content":"Park map ","reasoning_content":"hidden"}}]}\n\n',
      );
      await response.flush();
      await releaseReply.future;
      response.write(
        'data: {"choices":[{"delta":{"content":"ready."},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
      );
      await response.close();
    });
    final provider = CompatibleProvider(
      ProviderConfig(
        kind: ProviderKind.compatible,
        endpoint: 'http://127.0.0.1:${server.port}',
      ),
    );
    final firstChunk = Completer<String>();
    final chunks = <String>[];
    final reply = provider.decide(
      model: const ModelInfo(id: 'worker'),
      system: 'Write a park note.',
      input: '{}',
      schema: const {},
      signal: StopSignal(),
      onOutput: (text) {
        chunks.add(text);
        if (!firstChunk.isCompleted) firstChunk.complete(text);
      },
    );
    expect(
      await firstChunk.future.timeout(const Duration(seconds: 8)),
      'Park map ',
    );
    expect(requestedStreaming, isTrue);
    releaseReply.complete();
    expect((await reply).output, 'Park map ready.');
    expect(chunks, ['Park map ', 'ready.']);
  });

  test(
    'the worker streams before its reply finishes and skips a duplicate draft',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-worker-stream-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final releaseReply = Completer<void>();
      addTearDown(() {
        if (!releaseReply.isCompleted) releaseReply.complete();
        return server.close(force: true);
      });
      final provider = ProviderConfig(
        endpoint: 'http://127.0.0.1:${server.port}',
        model: 'worker',
      );
      const draft = {
        'action': 'update_draft',
        'arguments': {
          'title': 'Park survey',
          'body': 'The west path has shade throughout the afternoon.',
          'source_ids': <String>[],
        },
      };
      var turns = 0;
      final options = <List<Object?>>[];
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/tags') {
          response.write(
            jsonEncode({
              'models': [
                {'name': 'worker'},
              ],
            }),
          );
        } else if (request.uri.path == '/api/chat') {
          final input = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final context = object(
            jsonDecode(
              object((input['messages'] as List).last)['content'] as String,
            ),
          );
          options.add(
            (context['available_tools'] as List)
                .map((tool) => object(tool)['id'])
                .toList(),
          );
          final turn = ++turns;
          final output = jsonEncode(
            turn <= 2
                ? draft
                : {
                    'action': 'finish',
                    'arguments': {
                      'message': 'Survey ready.',
                      'source_ids': [],
                      'use_saved_draft': true,
                    },
                  },
          );
          if (turn == 1) {
            response.bufferOutput = false;
            response.writeln(
              jsonEncode({
                'message': {
                  'content': output.substring(0, 18),
                  'thinking': 'Hidden fixture',
                },
                'done': false,
              }),
            );
            await response.flush();
            await releaseReply.future;
          }
          response.writeln(
            jsonEncode({
              'message': {'content': turn == 1 ? output.substring(18) : output},
              'done': true,
              'done_reason': 'stop',
            }),
          );
        }
        await response.close();
      });
      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(() async {
        if (!releaseReply.isCompleted) releaseReply.complete();
        await agent.close();
      });
      final partial = agent.workerOutput.firstWhere((text) => text.isNotEmpty);
      final id = agent.submit(
        RunSpec(
          objective: 'Write short notes on the shade along the park path',
          sourceIds: [],
          output: OutputKind.answer,
          provider: provider,
          webDisabled: true,
        ),
      );
      expect(
        await partial.timeout(const Duration(seconds: 8)),
        jsonEncode(draft).substring(0, 18),
      );
      expect(store.run(id)!.step, 0);
      releaseReply.complete();
      await _waitFor(agent, store, id, RunStatus.answered);
      expect(turns, 3);
      expect(options.last, isNot(contains(draftTool.id)));
      expect(store.observations(id).map((entry) => entry['action']), [
        draftTool.id,
      ]);
      expect(store.run(id)!.summary, contains('The west path has shade'));
      expect(
        store
            .events(id)
            .where((event) => event.title == 'Duplicate draft skipped'),
        hasLength(1),
      );
      expect(agent.liveOutput, isEmpty);
    },
  );

  test(
    'a resumed draft reads a missing citation and keeps rotated evidence',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-citations-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String source(String title) => store.addSource(
        title: title,
        origin: 'https://example.org/${Uri.encodeComponent(title)}',
        kind: 'web',
        content: '$title recorded shaded paths around the park.',
      );
      final archived = source('Earlier park survey');
      final observed = source('Monthly survey');
      final unread = source('Autumn survey');
      final outside = source('Outside this run');
      final id = store.enqueue(
        RunSpec(
          objective: 'Update the park shade report from the attached surveys',
          sourceIds: [
            archived,
            observed,
            unread,
            for (var index = 3; index < maxRunSources; index++)
              source('Supplemental survey $index'),
          ],
          output: OutputKind.markdown,
          provider: ProviderConfig(
            endpoint: 'http://127.0.0.1:${server.port}',
            model: 'worker',
          ),
          webDisabled: true,
        ),
      );
      void recordRead(int step, String sourceId) => store.checkpoint(
        id: id,
        step: step,
        fingerprint: 'survey-$step',
        title: 'Read source',
        detail: '',
        result: {
          'action': 'read_source',
          'untrusted_result': {
            'id': sourceId,
            'text': store.sourceText(sourceId),
          },
        },
        sourceId: sourceId,
      );
      const firstFinding =
          'The earlier survey recorded shade on the west path.';
      const newFinding = 'The autumn survey confirmed shade on the east path.';
      recordRead(4, archived);
      store.checkpoint(
        id: id,
        step: 5,
        fingerprint: 'shade-draft',
        title: 'Working draft updated',
        detail: '',
        result: {
          'action': draftTool.id,
          'untrusted_result': {
            'title': 'Park shade report',
            'body': '# Park shade report\n\n$firstFinding',
            'source_ids': [archived],
          },
        },
      );
      recordRead(6, observed);
      store.attachToolSource(
        store.run(id)!,
        title: 'New survey',
        origin: 'https://example.org/new',
        kind: 'web',
        content: 'A new survey is available.',
        event: 'Collected a survey',
        rotateResearch: true,
      );
      expect(store.run(id)!.spec.sourceIds, isNot(contains(archived)));
      store.transition(
        id,
        RunStatus.review,
        'Checkpoint needs attention',
        'update_draft · Cite at least one source you read from the current scope.',
      );

      final contexts = <Json>[];
      final citationSchemas = <Json>[];
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/tags') {
          response.write(
            jsonEncode({
              'models': [
                {'name': 'worker'},
              ],
            }),
          );
        } else if (request.uri.path == '/api/chat') {
          final input = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final context = object(
            jsonDecode(
              object((input['messages'] as List).last)['content'] as String,
            ),
          );
          if (_replyToDraftPolish(response, context)) {
            await response.close();
            return;
          }
          contexts.add(context);
          final draft = (object(input['format'])['anyOf'] as List)
              .cast<Json>()
              .map((schema) => object(schema['properties']))
              .where(
                (properties) =>
                    object(properties['action'])['const'] == draftTool.id,
              )
              .firstOrNull;
          if (draft != null) {
            citationSchemas.add(
              object(
                object(object(draft['arguments'])['properties'])['source_ids'],
              ),
            );
          }
          final turn = contexts.length;
          final publishing = turn >= 4;
          final output = {
            'action': publishing ? markdownTool.id : draftTool.id,
            'arguments': {
              'title': 'Park shade report',
              'body': publishing ? '' : newFinding,
              'append': true,
              'source_ids': switch (turn) {
                1 => [unread],
                2 => [outside],
                3 => [unread, archived],
                _ => <String>[],
              },
            },
          };
          response.writeln(
            jsonEncode({
              'message': {'content': jsonEncode(output)},
              'done': true,
              'done_reason': 'stop',
            }),
          );
        }
        await response.close();
      });
      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      agent.resume(id);
      await _waitFor(agent, store, id, RunStatus.completed);

      expect(contexts, hasLength(4));
      expect(
        contexts.first['source_ids_read'],
        unorderedEquals([archived, observed]),
      );
      expect(contexts.first['working_draft_source_ids'], [archived]);
      expect(
        object(citationSchemas.first['items'])['enum'],
        unorderedEquals([archived, observed]),
      );
      expect(contexts[2]['recovery_guidance'], contains('source_ids_read'));
      expect(store.observationAt(id, 7)!['action'], 'read_source');
      expect(store.observationAt(id, 8)!['action'], draftTool.id);
      expect(store.evidence(id), {archived, observed, unread});
      expect(store.artifact(id)!.evidence, unorderedEquals([archived, unread]));
      expect(
        store.artifact(id)!.body,
        allOf(contains(firstFinding), contains(newFinding)),
      );
      expect(
        store.events(id).map((event) => event.title),
        contains('Reading evidence for the draft'),
      );
    },
  );

  test(
    'new model runs gather web evidence by default and honor uploaded sources',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-default-web-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final endpoint = 'http://127.0.0.1:${server.port}';
      store.saveWebServices(WebServices(searxng: endpoint));
      final provider = ProviderConfig(endpoint: endpoint, model: 'worker');
      final source = store.addSource(
        title: 'Uploaded survey',
        origin: 'Fixture',
        kind: 'text',
        content: 'Uploaded note contents remain local to this task.',
      );
      final queries = <String>[];
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/search':
            queries.add(request.uri.queryParameters['q']!);
            response.write(
              jsonEncode({
                'results': [
                  {
                    'title': 'Park tree shading',
                    'url': 'https://example.org/trees',
                    'content':
                        'Park tree shading reduces summer surface temperatures.',
                  },
                ],
              }),
            );
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'worker'},
                ],
              }),
            );
          case '/api/chat':
            final input = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final context = object(
              jsonDecode(
                object((input['messages'] as List).last)['content'] as String,
              ),
            );
            final read = (context['source_ids_read'] as List).cast<String>();
            final output = read.isEmpty
                ? {
                    'action': 'read_source',
                    'arguments': {'id': source},
                  }
                : {
                    'action': 'finish',
                    'arguments': {
                      'message': 'The selected evidence was reviewed.',
                      'source_ids': read,
                    },
                  };
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(output)},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });

      RunSpec goal(String objective, {List<String> selected = const []}) =>
          RunSpec(
            objective: objective,
            sourceIds: selected,
            output: OutputKind.answer,
            provider: provider,
          );
      final agent = AgentRuntime(
        store,
        gateway: _DefaultLookupFixture(store),
        onChange: () {},
        onNotice: fail,
      );
      addTearDown(agent.close);
      final normal = agent.submit(
        goal('Explain park tree shading', selected: [source]),
      );
      await _waitFor(agent, store, normal, RunStatus.completed);
      expect(queries, ['park tree shading']);
      expect(store.run(normal)!.spec.searchScope?.followPages, isTrue);
      expect(
        store.scopedSources(normal).map((entry) => entry['origin']),
        contains('SearXNG web search'),
      );

      final local = agent.submit(
        goal('Summarize the uploaded resource', selected: [source]),
      );
      await _waitFor(agent, store, local, RunStatus.completed);
      expect(store.run(local)!.spec.webDisabled, isTrue);
      expect(store.evidence(local), {source});
      expect(queries, hasLength(1));
      final unavailable = agent.submit(
        goal('Explain park walkway maintenance', selected: [source]),
      );
      await _waitFor(agent, store, unavailable, RunStatus.completed);
      expect(store.evidence(unavailable), {source});
      expect(store.run(unavailable)!.spec.research, isNull);
      expect(
        store.events(unavailable).map((event) => event.title),
        contains('Default web research unavailable'),
      );
      expect(
        configureNewRunResearch(
          goal('Work offline and explain park shade'),
          windows: true,
        ).research,
        isNull,
      );
      expect(
        configureNewRunResearch(
          goal('Calculate 7 + 5'),
          windows: true,
        ).research,
        isNull,
      );
      expect(
        configureNewRunResearch(
          goal(r'Summarize C:\private\report.txt'),
          windows: true,
        ).research,
        isNull,
      );
      expect(
        configureNewRunResearch(
          goal('Use the attached report and verify online', selected: [source]),
          windows: true,
        ).research,
        isNotNull,
      );
    },
  );

  test(
    'plan-only checkpoints wait for approved inputs and continue in place',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-research-inputs-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final provider = ProviderConfig(
        endpoint: 'http://127.0.0.1:${server.port}',
        model: 'worker',
      );
      final sourceId = store.addSource(
        title: 'Walkway survey',
        origin: 'Workspace',
        kind: 'text',
        content: 'The west walkway is shaded for three hours each afternoon.',
      );
      var workerCalls = 0;
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'worker'},
                ],
              }),
            );
          case '/api/chat':
            workerCalls++;
            final input = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final context = object(
              jsonDecode(
                object((input['messages'] as List).last)['content'] as String,
              ),
            );
            final read = (context['source_ids_read'] as List).contains(
              sourceId,
            );
            final action = read
                ? {
                    'action': 'finish',
                    'arguments': {
                      'message':
                          'The west walkway is shaded for three hours each afternoon.',
                      'source_ids': [sourceId],
                    },
                  }
                : {
                    'action': draftTool.id,
                    'arguments': {
                      'title': 'Walkway survey',
                      'body':
                          'I have prepared a plan to inspect shade conditions.',
                      'source_ids': [],
                    },
                  };
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(action)},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });

      String stage() {
        final id = store.enqueue(
          RunSpec(
            objective: 'Compare shade options for the park walkway',
            sourceIds: [],
            output: OutputKind.answer,
            provider: provider,
          ),
        );
        store.checkpoint(
          id: id,
          step: 1,
          fingerprint: 'walkway-plan',
          title: 'Recorded plan',
          detail: '',
          result: {
            'action': planTool.id,
            'untrusted_result': {
              'steps': ['Check walkway survey'],
            },
          },
        );
        store.transition(id, RunStatus.paused, 'Paused');
        return id;
      }

      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      final fresh = stage();
      agent.resume(fresh);
      await _waitFor(agent, store, fresh, RunStatus.review);
      expect(store.events(fresh).last.title, 'Research sources needed');
      expect(workerCalls, 1);
      expect(agent.canResume(store.run(fresh)!), isFalse);
      expect(agent.canReviewCheckpoint(store.run(fresh)!), isFalse);
      agent.resume(fresh);
      expect(store.run(fresh)!.status, RunStatus.review);
      expect(workerCalls, 1);

      final legacy = stage();
      store.event(
        legacy,
        'error',
        'Action rejected',
        'update_draft · The requested work is still pending. Take an authorized action, deliver the requested result, or name the specific blocker.',
      );
      store.transition(legacy, RunStatus.paused, 'Recovered checkpoint');
      expect(agent.canAddResearchInputs(store.run(legacy)!), isTrue);
      expect(agent.canResume(store.run(legacy)!), isFalse);
      expect(
        () => agent.continueWithResearchInputs(legacy, sourceIds: ['missing']),
        throwsFormatException,
      );
      expect(store.run(legacy)!.step, 1);
      agent.continueWithResearchInputs(legacy, sourceIds: [sourceId]);
      await _waitFor(agent, store, legacy, RunStatus.completed);
      expect(store.run(legacy)!.summary, contains('three hours'));
      expect(store.evidence(legacy), {sourceId});
      expect(store.observationAt(legacy, 1)!['action'], planTool.id);
      expect(store.observationAt(legacy, 2)!['action'], 'read_source');

      const approved = ResearchRequest(
        ResearchKind.web,
        'published park shade measurements',
        followPages: true,
      );
      store.queueCheckpointInputs(
        fresh,
        sourceIds: [],
        research: approved,
        visible: false,
        share: false,
      );
      expect(store.run(fresh)!.status, RunStatus.queued);
      expect(store.run(fresh)!.spec.research?.toJson(), approved.toJson());
      expect(store.run(fresh)!.step, 1);
    },
  );

  test(
    'a rejected draft plan reads evidence and preserves exact passage edits',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-edit-draft-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final provider = ProviderConfig(
        endpoint: 'http://127.0.0.1:${server.port}',
        model: 'worker',
      );
      String source(String title, String content) => store.addSource(
        title: title,
        origin: 'Workspace',
        kind: 'text',
        content: content,
      );
      final previous = source(
        'Park survey',
        'The earlier park survey recorded 34 oak trees.',
      );
      final followUp = source(
        'Recount',
        'The recount measured 35 oaks in December, at the north entrance.',
      );
      final kept = List.filled(
        140,
        'Existing trail notes must stay exactly as written. These were recorded by the park staff.',
      ).join('\n\n');
      const section = '## Method\n\nThe location was not yet recorded.';
      final oldDraft =
          '# Park report\n\n## Research plan\n\nCheck the counts.\n\n## Documented findings\n\n'
          'The park has 34 oaks.\n\n$kept\n\nThe survey date is unknown.\n\n$section\n\n## Sources\n\nPark survey\n';
      final edit = {
        'edits': [
          {'match': '34 oaks', 'replacement': '35 oaks'},
          {
            'match': 'The survey date is unknown.',
            'replacement': 'The recount was conducted in December.',
          },
          {
            'match': section,
            'replacement':
                '## Method\n\nThe recount was taken at the north entrance.',
          },
        ],
        'source_ids': [followUp],
      };
      final decisions = [
        {
          'action': draftTool.id,
          'arguments': {
            'title': 'Park report',
            'body': 'I have prepared a plan to read the recount.',
            'source_ids': [previous],
          },
        },
        {
          'action': readDraftTool.id,
          'arguments': {'find': '## Method'},
        },
        {'action': editDraftTool.id, 'arguments': edit},
        {
          'action': markdownTool.id,
          'arguments': {
            'title': 'Park report',
            'body': '',
            'source_ids': [],
            'append': true,
          },
        },
      ];
      final toolOffers = <List<String>>[];
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'worker'},
                ],
              }),
            );
          case '/api/chat':
            final input = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final context = object(
              jsonDecode(
                object((input['messages'] as List).last)['content'] as String,
              ),
            );
            if (_replyToDraftPolish(response, context)) break;
            toolOffers.add(
              (context['available_tools'] as List)
                  .cast<Json>()
                  .map((tool) => tool['id'] as String)
                  .toList(),
            );
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(decisions.removeAt(0))},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });
      final id = store.enqueue(
        RunSpec(
          objective: 'Update the park survey report',
          sourceIds: [previous, followUp],
          output: OutputKind.markdown,
          provider: provider,
          webDisabled: true,
        ),
      );
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'survey-read',
        title: 'Read source',
        detail: '',
        result: {'action': 'read_source'},
        sourceId: previous,
      );
      store.checkpoint(
        id: id,
        step: 2,
        fingerprint: 'survey-draft',
        title: 'Working draft updated',
        detail: '',
        result: {
          'action': draftTool.id,
          'untrusted_result': {
            'title': 'Park report',
            'body': oldDraft,
            'source_ids': [previous],
          },
        },
      );
      store.transition(id, RunStatus.review, 'Checkpoint needs attention');
      final gateway = Gateway(store);
      expect(
        () => gateway.invoke(store.run(id)!, editDraftTool.id, {
          'edits': [
            {'match': 'Existing trail notes', 'replacement': 'Changed'},
          ],
        }, StopSignal()),
        throwsFormatException,
      );
      expect(workerDraft(store.observations(id))!.body, oldDraft);
      final agent = AgentRuntime(
        store,
        gateway: gateway,
        onChange: () {},
        onNotice: fail,
      );
      addTearDown(agent.close);
      agent.sendDirection(
        id,
        'Keep existing trail notes and edit the count, date, and methodology with details from the recount.',
      );
      await _waitFor(agent, store, id, RunStatus.completed);
      expect(
        store.events(id).map((event) => event.title),
        contains('Gathering evidence for the draft'),
      );
      expect(toolOffers[1], containsAll([readDraftTool.id, editDraftTool.id]));
      final draftRead = object(store.observationAt(id, 4)!['untrusted_result']);
      expect(draftRead['text'], contains(section));
      expect(draftRead['offset'] as int, greaterThan(11000));
      final artifact = store.artifact(id)!;
      expect(artifact.evidence, [previous, followUp]);
      expect(
        artifact.body,
        '${oldDraft.replaceFirst('34 oaks', '35 oaks').replaceFirst('The survey date is unknown.', 'The recount was conducted in December.').replaceFirst(section, '## Method\n\nThe recount was taken at the north entrance.').trimRight()}\n\n## Sources\n\n- `Recount` · `Workspace`\n',
      );
    },
  );

  test(
    'detailed research continues until the requested topics have evidence',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-research-depth-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final gateway = _PublisherFixture(store);
      final provider = ProviderConfig(
        endpoint: 'http://127.0.0.1:${server.port}',
        model: 'worker',
      );
      const topic = 'Park canopy coverage';
      const links = [
        'https://example.com/measurements',
        'https://example.com/secondary',
        'https://example.org/comparison',
        'https://data.example.org/methods',
        'https://a.example.org/seasonality',
        'https://b.example.org/uncertainty',
      ];
      final detail = List.generate(
        80,
        (index) =>
            'Sample ${index + 1} compares canopy coverage across the parks and records the measurement conditions.',
      ).join('\n\n');
      expect(detail.length, greaterThan(4500));
      var requestedSynthesis = false;
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'worker'},
                ],
              }),
            );
          case '/api/chat':
            final payload = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final messages = (payload['messages'] as List).cast<Json>();
            final context = object(
              jsonDecode(messages.last['content'] as String),
            );
            final sources = (context['source_scope'] as List).cast<Json>();
            final publishers = sources
                .where((source) => links.contains(source['origin']))
                .toList();
            final objective = context['operator_objective'] as String;
            final target = objective.contains('one measurement') ? 1 : 5;
            final covered = publishers.length >= target;
            requestedSynthesis |= (messages.first['content'] as String)
                .contains('stand-alone synthesis');
            response.writeln(
              jsonEncode({
                'message': {
                  'content': jsonEncode({
                    'action': 'finish',
                    'arguments': {
                      'message': covered
                          ? detail
                          : 'A quick summary of search results.',
                      'source_ids': (covered ? publishers : [sources.first])
                          .map((row) => row['id'])
                          .toList(),
                      if (!objective.contains('brief summary'))
                        'research_coverage': {
                          'supported_topics': [
                            for (final (index, source) in publishers.indexed)
                              {
                                'topic': 'Canopy question ${index + 1}',
                                'source_ids': [source['id']],
                              },
                          ],
                          'open_questions': [
                            for (
                              var index = publishers.length;
                              index < target;
                              index++
                            )
                              'Canopy question ${index + 1}',
                          ],
                        },
                    },
                  }),
                },
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });

      String seed(String objective, {bool expandable = true}) {
        const scope = ResearchRequest(
          ResearchKind.web,
          topic,
          followPages: true,
        );
        final id = store.enqueue(
          RunSpec(
            objective: objective,
            sourceIds: [],
            output: OutputKind.answer,
            provider: provider,
            searchScope: expandable ? scope : null,
            maxSteps: 4,
          ),
        );
        final source = store.attachToolSource(
          store.run(id)!,
          title: 'Web search · $topic',
          origin: 'SearXNG web search',
          kind: 'web',
          content: 'Search results only.',
          approvedLinks: expandable ? links : [links.first],
          event: 'Public source collected',
        );
        store.checkpoint(
          id: id,
          step: 1,
          fingerprint: 'search-snapshot',
          title: 'Read source',
          detail: '',
          result: {'action': 'read_source'},
          sourceId: source,
        );
        store.transition(id, RunStatus.paused, 'Paused');
        return id;
      }

      final agent = AgentRuntime(
        store,
        gateway: gateway,
        onChange: () {},
        onNotice: fail,
      );
      addTearDown(agent.close);
      final detailed = seed('Research park canopy coverage in detail');
      agent.resume(detailed);
      await _waitFor(agent, store, detailed, RunStatus.completed);
      expect(gateway.opened, [links.first, ...links.skip(2)]);
      expect(requestedSynthesis, isTrue);
      expect(store.previousAnswer(detailed), contains(detail));
      expect(
        store.events(detailed).map((event) => event.title),
        containsAll(['Research continued', 'Research coverage checked']),
      );

      final narrow = seed('Research one measurement of park canopy coverage');
      agent.resume(narrow);
      await _waitFor(agent, store, narrow, RunStatus.completed);
      expect(gateway.opened, [links.first, ...links.skip(2), links.first]);

      final brief = seed(
        'Research park canopy coverage and give a brief summary',
      );
      agent.resume(brief);
      await _waitFor(agent, store, brief, RunStatus.completed);
      expect(gateway.opened, hasLength(6));
      expect(store.run(brief)!.summary, contains('quick summary'));

      final limited = seed('Research the canopy data gaps', expandable: false);
      agent.resume(limited);
      await _waitFor(agent, store, limited, RunStatus.completed);
      expect(gateway.opened, hasLength(7));
      expect(store.run(limited)!.summary, contains('Open research questions'));
      expect(
        store.events(limited).map((event) => event.title),
        contains('Research coverage limited'),
      );
    },
  );

  test('counted research keeps its sections and publishes the full answer', () async {
    final directory = Directory.systemTemp.createTempSync(
      'xpozio-research-sections-',
    );
    final store = Store.open(directory: directory);
    addTearDown(() {
      store.close();
      directory.deleteSync(recursive: true);
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final source = store.addSource(
      title: 'Shade structures survey',
      origin: 'https://example.org/survey',
      kind: 'text',
      content:
          'The survey compared pergolas, trees, and shade sails at three parks.',
    );
    String section(int number, String heading) =>
        '## $number. $heading\n\n${List.generate(72, (index) => 'Observation ${index + 1} records the shade area, installation conditions, and measurement method for $heading.').join('\n\n')}';
    final first = section(1, 'Pergolas');
    final second = section(2, 'Trees');
    final third = section(3, 'Shade sails');
    final id = store.enqueue(
      RunSpec(
        objective:
            'Write detailed notes on 3 documented examples of park shade structures',
        sourceIds: [source],
        output: OutputKind.answer,
        provider: ProviderConfig(
          endpoint: 'http://127.0.0.1:${server.port}',
          model: 'worker',
        ),
        webDisabled: true,
        maxSteps: 4,
      ),
    );
    store.checkpoint(
      id: id,
      step: 1,
      fingerprint: 'shade-structures-read',
      title: 'Read source',
      detail: '',
      result: {'action': 'read_source'},
      sourceId: source,
    );
    store.transition(id, RunStatus.paused, 'Paused');

    var turns = 0;
    final prompts = <Json>[];
    server.listen((request) async {
      final response = request.response;
      if (request.uri.path == '/api/tags') {
        response.write(
          jsonEncode({
            'models': [
              {'name': 'worker'},
            ],
          }),
        );
      } else if (request.uri.path == '/api/chat') {
        final input = object(
          jsonDecode(await utf8.decoder.bind(request).join()),
        );
        prompts.add(
          object(
            jsonDecode(
              object((input['messages'] as List).last)['content'] as String,
            ),
          ),
        );
        final turn = ++turns;
        final append = turn == 3 || turn == 5;
        final result = {
          'action': append ? draftTool.id : 'finish',
          'arguments': {
            if (append) ...{
              'title': 'Research notes',
              'body': turn == 3 ? second : third,
              'append': true,
            } else ...{
              'message': turn == 1 ? first : 'Compiled research notes.',
              if (turn > 1) 'use_saved_draft': true,
            },
            'source_ids': [source],
          },
        };
        response.writeln(
          jsonEncode({
            'message': {'content': jsonEncode(result)},
            'done': true,
            'done_reason': 'stop',
          }),
        );
      }
      await response.close();
    });
    final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
    addTearDown(agent.close);
    agent.resume(id);
    await _waitFor(agent, store, id, RunStatus.completed);
    expect(turns, 6);
    expect(
      prompts[2]['recovery_guidance'],
      contains('1 of 3 requested entries'),
    );
    final summary = store.run(id)!.summary;
    expect(summary.length, greaterThan(maxDetailedAnswerChars));
    expect(summary, allOf(contains(first), contains(second), contains(third)));
    expect(summary, contains('https://example.org/survey'));
    expect(
      store.events(id).map((event) => event.title),
      contains('Research continued'),
    );
    expect(store.previousAnswer(id), summary);
  });

  test('a missing review verdict preserves the completed report', () async {
    final directory = Directory.systemTemp.createTempSync(
      'xpozio-report-review-',
    );
    final store = Store.open(directory: directory);
    addTearDown(() {
      store.close();
      directory.deleteSync(recursive: true);
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final endpoint = 'http://127.0.0.1:${server.port}';
    final reviewer = ReviewerConfig(
      provider: ProviderConfig(endpoint: endpoint, model: 'reviewer'),
    );
    final sourceId = store.addSource(
      title: 'Park survey',
      origin: 'Workspace',
      kind: 'text',
      content: 'The survey counted 34 oak trees.',
    );
    final reviewPhases = <String>[];
    final reviewThinking = <Object?>[];
    var reviewerDecision = 'length';
    var workerCalls = 0;
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/api/tags':
          response.write(
            jsonEncode({
              'models': [
                {'name': 'worker'},
              ],
            }),
          );
        case '/api/show':
          response.write(
            jsonEncode({
              'capabilities': ['completion'],
            }),
          );
        case '/api/chat':
          final input = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final reviewing = input['model'] == 'reviewer';
          final Json result;
          if (reviewing) {
            final message = object((input['messages'] as List).last);
            final context = object(jsonDecode(message['content'] as String));
            reviewPhases.add(context['phase'] as String);
            reviewThinking.add(input['think']);
            result = {
              'decision': reviewerDecision == 'length'
                  ? 'proceed'
                  : reviewerDecision,
              'feedback': 'Review of the park survey.',
              'next_tool': '',
              'target': '',
            };
          } else {
            workerCalls++;
            result = {
              'action': markdownTool.id,
              'arguments': {
                'title': 'Park survey',
                'body': 'The survey counted 34 oak trees.',
                'source_ids': [sourceId],
              },
            };
          }
          final truncated = reviewing && reviewerDecision == 'length';
          response.writeln(
            jsonEncode({
              'message': {'content': truncated ? '' : jsonEncode(result)},
              'done': true,
              'done_reason': truncated ? 'length' : 'stop',
            }),
          );
      }
      await response.close();
    });

    String stage(int step) {
      final id = store.enqueue(
        RunSpec(
          objective: 'Write the park survey report',
          sourceIds: [sourceId],
          output: OutputKind.markdown,
          provider: ProviderConfig(endpoint: endpoint, model: 'worker'),
          webDisabled: true,
          maxSteps: 4,
        ),
      );
      store.checkpoint(
        id: id,
        step: step,
        fingerprint: 'park-source-read',
        title: 'Read source',
        detail: '',
        result: {'action': 'read_source'},
        sourceId: sourceId,
      );
      store.transition(id, RunStatus.paused, 'Paused');
      return id;
    }

    final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
    addTearDown(agent.close);
    void requestReview(String id) => agent.resumeWithReviewer(
      id,
      reviewer,
      extraActions: 0,
      shareWithReviewer: false,
    );

    final id = stage(1);
    requestReview(id);
    await _waitFor(agent, store, id, RunStatus.saved);
    final body = store.artifact(id)!.body;
    final savedStep = store.run(id)!.step;
    expect(body, contains('34 oak trees'));
    expect(store.artifact(id)!.evidence, [sourceId]);
    expect(store.run(id)!.summary, contains('could not return a verdict'));
    expect(workerCalls, 1);
    expect(reviewPhases, ['checkpoint', 'draft']);
    expect(reviewThinking, [false, false]);

    store.transition(
      id,
      RunStatus.review,
      'Checkpoint draft still needs review',
    );
    expect(agent.canResume(store.run(id)!), isTrue);
    agent.resume(id);
    await _waitFor(agent, store, id, RunStatus.saved);
    expect(store.run(id)!.step, savedStep);
    expect(store.artifact(id)!.body, body);
    expect(workerCalls, 1);
    expect(reviewPhases, ['checkpoint', 'draft']);

    reviewerDecision = 'accept';
    expect(agent.canReviewCheckpoint(store.run(id)!), isTrue);
    requestReview(id);
    await _waitFor(agent, store, id, RunStatus.completed);
    expect(store.artifact(id)!.body, body);
    expect(workerCalls, 1);
    expect(reviewPhases, ['checkpoint', 'draft', 'draft']);

    reviewerDecision = 'revise';
    final revision = stage(3);
    requestReview(revision);
    await _waitFor(agent, store, revision, RunStatus.review);
    expect(store.artifact(revision), isNotNull);
    expect(store.events(revision).last.title, 'Draft needs review');
  });

  test(
    'long reports save and a resumed run can publish its saved draft',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-report-save-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final provider = ProviderConfig(
        endpoint: 'http://127.0.0.1:${server.port}',
        model: 'worker',
      );
      final body = List.generate(
        150,
        (index) =>
            'Survey entry ${index + 1} recorded tree canopy coverage and the extent of shade along the trail.',
      ).join('\n\n');
      expect(body.length, greaterThan(11000));
      final sourceId = store.addSource(
        title: 'Park field notes',
        origin: 'Workspace',
        kind: 'text',
        content: 'Surveyors recorded tree canopy and shade.',
      );
      const longObjective = 'Write a park survey report';
      final inputs = <Json>[];
      final schemaLimits = <int>[];
      final phases = <String>[];
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'worker'},
                ],
              }),
            );
          case '/api/show':
            response.write(
              jsonEncode({
                'capabilities': ['completion'],
              }),
            );
          case '/api/chat':
            final payload = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final message = object((payload['messages'] as List).last);
            final context = object(jsonDecode(message['content'] as String));
            if (_replyToDraftPolish(response, context)) break;
            final Json output;
            if (context['phase'] case final String phase) {
              phases.add(phase);
              output = {'decision': 'proceed', 'feedback': 'Proceed.'};
            } else {
              inputs.add(context);
              final actions = (object(payload['format'])['anyOf'] as List)
                  .cast<Json>();
              final save = actions
                  .map((item) => object(item['properties']))
                  .firstWhere(
                    (item) =>
                        object(item['action'])['const'] == markdownTool.id,
                  );
              final fields = object(object(save['arguments'])['properties']);
              schemaLimits.add(object(fields['body'])['maxLength'] as int);
              final long = context['operator_objective'] == longObjective;
              output = {
                'action': markdownTool.id,
                'arguments': {
                  'title': 'Park survey',
                  'body': long ? body : '',
                  'source_ids': long ? [sourceId] : [],
                  if (!long && context['recovery_guidance'] != null)
                    'append': true,
                },
              };
            }
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(output)},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });

      String enqueue(String objective) {
        final id = store.enqueue(
          RunSpec(
            objective: objective,
            sourceIds: [sourceId],
            output: OutputKind.markdown,
            provider: provider,
            webDisabled: true,
          ),
        );
        store.checkpoint(
          id: id,
          step: 1,
          fingerprint: 'prior-source-read',
          title: 'Read source',
          detail: '',
          result: {'action': 'read_source'},
          sourceId: sourceId,
        );
        store.transition(id, RunStatus.paused, 'Paused');
        return id;
      }

      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      final long = enqueue(longObjective);
      agent.resume(long);
      await _waitFor(agent, store, long, RunStatus.completed);
      final saved = store.artifact(long)!;
      expect(saved.body, contains(body));
      expect(saved.evidence, [sourceId]);

      final resumed = enqueue('Publish the tree canopy survey');
      store.checkpoint(
        id: resumed,
        step: 2,
        fingerprint: 'prior-report-draft',
        title: 'Working draft updated',
        detail: 'Park survey',
        result: {
          'action': draftTool.id,
          'untrusted_result': {
            'title': saved.title,
            'body': saved.body,
            'source_ids': saved.evidence,
          },
        },
      );
      agent.resume(resumed);
      await _waitFor(agent, store, resumed, RunStatus.completed);
      expect(store.artifact(resumed)!.body, saved.body);
      expect(store.artifact(resumed)!.evidence, [sourceId]);
      expect(inputs, hasLength(3));
      expect(
        inputs.last['recovery_guidance'],
        contains('Report body is empty'),
      );
      expect(inputs.last['recovery_guidance'], contains('set append to true'));
      expect(schemaLimits, everyElement(maxReportSectionChars));
      expect(phases, isEmpty);
    },
  );

  test(
    'worker fallback is opt-in and can be turned off before resuming',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-worker-fallback-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final endpoint = 'http://127.0.0.1:${server.port}';
      final workers = <String>[];
      final reviewPhases = <String>[];
      var selectedModelAvailable = false;

      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'selected'},
                  {'name': 'backup'},
                ],
              }),
            );
          case '/api/show':
            response.write(
              jsonEncode({
                'capabilities': ['completion'],
              }),
            );
          case '/api/chat':
            final input = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final model = input['model'] as String;
            final Json output;
            if (model == 'reviewer') {
              final message = object((input['messages'] as List).last);
              final context = object(jsonDecode(message['content'] as String));
              final phase = context['phase'] as String;
              reviewPhases.add(phase);
              output = {
                'decision': phase == 'draft' ? 'accept' : 'proceed',
                'feedback': 'Use the saved checkpoint.',
                'next_tool': '',
                'target': '',
              };
            } else {
              workers.add(model);
              if (model == 'selected' && !selectedModelAvailable) {
                response.statusCode = HttpStatus.badRequest;
                await response.close();
                return;
              }
              output = {
                'action': 'finish',
                'arguments': {'message': 'Four plus five equals nine.'},
              };
            }
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(output)},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });

      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      final id = agent.submit(
        RunSpec(
          objective: 'What is four plus five?',
          sourceIds: [],
          output: OutputKind.answer,
          webDisabled: true,
          provider: ProviderConfig(endpoint: endpoint, model: 'selected'),
          reviewer: ReviewerConfig(
            provider: ProviderConfig(endpoint: endpoint, model: 'reviewer'),
          ),
        ),
      );
      await _waitFor(agent, store, id, RunStatus.review);
      expect(store.run(id)!.model, 'selected');
      expect(store.run(id)!.summary, contains('Worker model fallback is off'));
      expect(workers, ['selected']);
      expect(reviewPhases, ['recovery']);

      store.setWorkerModelFallback(true);
      agent.resume(id);
      await _waitFor(agent, store, id, RunStatus.answered);
      expect(store.run(id)!.model, 'backup');
      expect(workers, ['selected', 'selected', 'backup']);
      expect(
        store
            .events(id)
            .where((event) => event.title == 'Switched worker model'),
        hasLength(1),
      );

      store.setWorkerModelFallback(false);
      selectedModelAvailable = true;
      agent.reopenForReply(store.run(id)!);
      agent.reply(id, store.pendingQuestion(id)!.id, 'Please confirm.');
      await _waitFor(agent, store, id, RunStatus.answered);
      expect(store.run(id)!.model, 'selected');
      expect(workers, ['selected', 'selected', 'backup', 'selected']);
      expect(reviewPhases, ['recovery', 'draft']);
    },
  );

  test('source deletion handles batches and leaves unrelated runs intact', () {
    final directory = Directory.systemTemp.createTempSync(
      'xpozio-source-delete-',
    );
    final store = Store.open(directory: directory);
    addTearDown(() {
      store.close();
      directory.deleteSync(recursive: true);
    });
    String add(String title, String kind) => store.addSource(
      title: title,
      origin: 'Fixture',
      kind: kind,
      content: 'Contents of $title',
    );
    final first = add('First page', 'web');
    final second = add('Second note', 'text');
    final third = add('Third report', 'run');
    String run(List<String> ids) => store.enqueue(
      RunSpec(
        objective: 'Summarize the selected sources',
        sourceIds: ids,
        output: OutputKind.answer,
        provider: const ProviderConfig(),
      ),
    );
    final affected = run([first, second]);
    final unrelated = run([third]);
    final savedReport = run([first]);
    store.complete(
      savedReport,
      'Report saved.',
      'Fixture evidence.',
      artifact: Artifact.create('Report', 'Saved body', OutputKind.markdown, [
        first,
      ]),
    );
    for (final (id, source) in [(affected, first), (unrelated, third)]) {
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'read-$source',
        title: 'Read source',
        detail: '',
        result: {'action': 'read_source'},
        sourceId: source,
      );
    }
    expect(store.deleteSources([first, first, second, 'unknown']), 2);
    expect(store.sources().map((source) => source.id), [third]);
    expect(store.run(affected)!.status, RunStatus.cancelled);
    expect(store.evidence(affected), isEmpty);
    expect(store.observations(affected), isEmpty);
    expect(
      store
          .events(affected)
          .where((event) => event.title == 'Source scope revoked'),
      hasLength(1),
    );
    expect(store.evidence(unrelated), {third});
    expect(store.observations(unrelated), hasLength(1));
    expect(store.artifact(savedReport)!.body, 'Saved body');
    store.deleteSource(third);
    expect(store.sources(), isEmpty);
    expect(store.deleteSources([first, third]), 0);
  });

  test('a reopened plan-only answer resumes work or stops at review', () async {
    final directory = Directory.systemTemp.createTempSync('xpozio-plan-loop-');
    final store = Store.open(directory: directory);
    addTearDown(() {
      store.close();
      directory.deleteSync(recursive: true);
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final endpoint = 'http://127.0.0.1:${server.port}';
    final sourceId = store.addSource(
      title: 'Park survey',
      origin: 'Workspace',
      kind: 'text',
      content: 'The park survey recorded 34 oak trees and 17 maples.',
    );
    const plan =
        'I have prepared a research plan to summarize the park.\n\n'
        '**Plan Summary:**\n1. Review the survey.\n2. Report the tree counts.';
    final workerInputs = <Json>[];
    final requestedContexts = <int>[];
    final reviewerPhases = <String>[];
    late List<Json> decisions;
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/api/tags':
          response.write(
            jsonEncode({
              'models': [
                {
                  'name': 'worker',
                  'details': {'context_length': 24576},
                },
              ],
            }),
          );
        case '/api/show':
          response.write(
            jsonEncode({
              'capabilities': ['completion'],
            }),
          );
        case '/api/chat':
          final input = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final message = object((input['messages'] as List).last);
          final context = object(jsonDecode(message['content'] as String));
          final reviewing = input['model'] == 'reviewer';
          if (reviewing) {
            reviewerPhases.add(context['phase'] as String);
          } else {
            workerInputs.add(context);
            requestedContexts.add(object(input['options'])['num_ctx'] as int);
          }
          response.writeln(
            jsonEncode({
              'message': {
                'content': reviewing
                    ? ''
                    : jsonEncode(
                        decisions.isNotEmpty
                            ? decisions.removeAt(0)
                            : {
                                'action': 'blocked',
                                'arguments': {
                                  'message': 'Fixture decisions exhausted.',
                                },
                              },
                      ),
              },
              'done': true,
              'done_reason': reviewing ? 'length' : 'stop',
            }),
          );
      }
      await response.close();
    });
    String enqueue(String objective, {List<String> sources = const []}) =>
        store.enqueue(
          RunSpec(
            objective: objective,
            sourceIds: sources,
            output: OutputKind.answer,
            webDisabled: true,
            provider: ProviderConfig(endpoint: endpoint, model: 'worker'),
            reviewer: ReviewerConfig(
              provider: ProviderConfig(endpoint: endpoint, model: 'reviewer'),
            ),
          ),
        );
    final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
    addTearDown(agent.close);

    final resumed = enqueue('Summarize the park survey', sources: [sourceId]);
    store.checkpoint(
      id: resumed,
      step: 1,
      fingerprint: 'legacy-plan-draft',
      title: 'Working draft updated',
      detail: 'Park survey plan',
      result: {
        'action': draftTool.id,
        'untrusted_result': {
          'title': 'Park survey plan',
          'body': plan,
          'source_ids': [],
        },
      },
    );
    store.transition(resumed, RunStatus.answered, 'Answer provided', plan);
    store.saveProvider(
      ProviderConfig(
        endpoint: endpoint,
        model: 'another-model',
        contextTokens: 32768,
      ),
    );
    agent.reopenForReply(store.run(resumed)!);
    decisions = [
      {
        'action': 'finish',
        'arguments': {
          'message': plan,
          'source_ids': [sourceId],
        },
      },
      {
        'action': 'read_source',
        'arguments': {'id': sourceId},
      },
      {
        'action': 'finish',
        'arguments': {
          'message': 'The survey recorded 34 oak trees and 17 maples.',
          'source_ids': [sourceId],
        },
      },
    ];
    agent.reply(resumed, store.pendingQuestion(resumed)!.id, 'Go ahead.');
    await _waitFor(agent, store, resumed, RunStatus.completed);
    expect(workerInputs.first, isNot(contains('untrusted_working_draft')));
    expect(workerInputs.first, isNot(contains('untrusted_previous_answer')));
    expect(
      workerInputs[1]['recovery_guidance'],
      contains('work is still pending'),
    );
    expect(store.run(resumed)!.summary, contains('34 oak trees'));
    expect(store.evidence(resumed), {sourceId});
    expect(store.run(resumed)!.spec.provider.model, 'worker');
    expect(store.run(resumed)!.spec.provider.contextTokens, 32768);
    expect(requestedContexts, [24576, 24576, 24576]);
    expect(reviewerPhases, ['step', 'draft']);

    reviewerPhases.clear();
    final stalled = enqueue('Summarize the park survey');
    decisions = [
      {
        'action': draftTool.id,
        'arguments': {
          'title': 'Park survey plan',
          'body': plan,
          'source_ids': [],
        },
      },
      {
        'action': 'ask_user',
        'arguments': {
          'question': 'Should I proceed with checking the tree counts?',
        },
      },
    ];
    agent.wake();
    await _waitFor(agent, store, stalled, RunStatus.review);
    expect(store.run(stalled)!.step, 0);
    expect(store.questions(stalled), isEmpty);
    expect(reviewerPhases, isEmpty);

    final planning = enqueue('Write a plan for checking the park survey');
    decisions = [
      {
        'action': 'finish',
        'arguments': {'message': plan},
      },
    ];
    agent.wake();
    await _waitFor(agent, store, planning, RunStatus.answered);
    expect(store.run(planning)!.summary, contains('Plan Summary'));
  });

  test(
    'draft-only retries stop without spending more reviewer calls',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-draft-progress-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final endpoint = 'http://127.0.0.1:${server.port}';
      final draftOffered = <bool>[];
      final reviewerCalls = <String>[];
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'worker'},
                ],
              }),
            );
          case '/api/show':
            response.write(
              jsonEncode({
                'capabilities': ['completion'],
              }),
            );
          case '/api/chat':
            final input = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final message = object((input['messages'] as List).last);
            final context = object(jsonDecode(message['content'] as String));
            final Json result;
            if (input['model'] == 'reviewer') {
              reviewerCalls.add(context['phase'] as String);
              result = {
                'decision': 'proceed',
                'feedback': 'Look for new evidence.',
                'next_tool': '',
                'target': '',
              };
            } else {
              draftOffered.add(
                (context['available_tools'] as List).cast<Json>().any(
                  (tool) => tool['id'] == draftTool.id,
                ),
              );
              result = {
                'action': draftTool.id,
                'arguments': {
                  'title': 'Draft',
                  'body': 'Draft wording ${draftOffered.length}',
                  'source_ids': [],
                  'append': true,
                },
              };
            }
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(result)},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });
      final id = store.enqueue(
        RunSpec(
          objective: 'Outline a short announcement',
          sourceIds: [],
          output: OutputKind.answer,
          webDisabled: true,
          provider: ProviderConfig(endpoint: endpoint, model: 'worker'),
          reviewer: ReviewerConfig(
            provider: ProviderConfig(endpoint: endpoint, model: 'reviewer'),
          ),
        ),
      );
      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      agent.wake();
      await _waitFor(agent, store, id, RunStatus.review);
      expect(draftOffered, [true, false, false]);
      expect(reviewerCalls, isEmpty);
      expect(store.run(id)!.step, 1);
      expect(
        workingReport(store, store.run(id)!)!.body,
        contains('Draft wording 1'),
      );
      expect(store.run(id)!.summary, contains('working draft is saved'));

      agent.resume(id);
      await _waitFor(agent, store, id, RunStatus.review);
      expect(draftOffered.skip(3), [false, false]);
      expect(store.run(id)!.step, 1);
      expect(reviewerCalls, isEmpty);

      store.queueRunDirection(
        id,
        'Add the event date to the draft.',
        writeReport: false,
      );
      store.pickUpDirections(id);
      expect(draftInputsChanged(store, id, store.observations(id)), isTrue);
    },
  );

  test(
    'non-job follow-ups can resume web research and cite archived sources',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-general-research-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final endpoint = 'http://127.0.0.1:${server.port}';
      store.saveWebServices(WebServices(searxng: endpoint));
      final sources = [
        store.addSource(
          title: 'Project notes',
          origin: 'Project',
          kind: 'text',
          content: 'Solar project notes',
        ),
        for (var index = 1; index < maxRunSources; index++)
          store.addSource(
            title: 'Research $index',
            origin: 'https://example.com/solar/$index',
            kind: 'web',
            content: 'Solar costs; ${index == 1 ? 'anchorconcept' : 'report'}.',
          ),
      ];
      var searches = 0;
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/search':
            searches++;
            response.write(
              jsonEncode({
                'results': [
                  {
                    'title': 'Solar costs and projections',
                    'url': 'https://example.com/new/$searches',
                    'content': 'A new report on solar costs and projections.',
                  },
                ],
              }),
            );
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'fixture'},
                ],
              }),
            );
          case '/api/chat':
            final input = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final message = object((input['messages'] as List).last);
            final context = object(jsonDecode(message['content'] as String));
            final focuses = context['available_search_focuses'] as List?;
            final action = focuses != null && searches < 5
                ? {
                    'action': refineWebSearchTool.id,
                    'arguments': {'focus': focuses.first},
                  }
                : {
                    'action': 'finish',
                    'arguments': {
                      'message': 'Research complete.',
                      'source_ids': [sources[1]],
                    },
                  };
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(action)},
                'done': true,
                'done_reason': 'stop',
              }),
            );
        }
        await response.close();
      });
      const scope = ResearchRequest(
        ResearchKind.web,
        'solar costs and projections',
        followPages: true,
      );
      final parent = store.enqueue(
        RunSpec(
          objective: 'Research solar costs',
          sourceIds: sources,
          output: OutputKind.answer,
          provider: ProviderConfig(endpoint: endpoint, model: 'fixture'),
          searchScope: scope,
        ),
      );
      for (final (index, source) in sources.indexed) {
        store.checkpoint(
          id: parent,
          step: index + 1,
          fingerprint: 'initial-$index',
          title: 'Read source',
          detail: '',
          result: {'action': 'read_source'},
          sourceId: source,
        );
      }
      store.transition(parent, RunStatus.review, 'Checkpoint needs attention');
      final id = store.enqueueEvidenceFollowUp(
        parent,
        'Keep researching the projections.',
        OutputKind.answer,
        share: false,
        notepad: false,
        calculator: false,
      );
      store.transition(id, RunStatus.review, 'Checkpoint needs attention');
      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      agent.resume(id);
      await _waitFor(agent, store, id, RunStatus.completed);
      final current = store.run(id)!;
      expect(searches, 5);
      expect(current.spec.sourceIds, hasLength(maxRunSources));
      expect(current.spec.sourceIds, contains(sources.first));
      expect(current.spec.sourceIds, isNot(contains(sources[1])));
      expect(current.summary, contains('https://example.com/solar/1'));
      expect(store.searchSources(id, 'anchorconcept').single['id'], sources[1]);
      final gateway = Gateway(store);
      final archived = await gateway.invoke(current, 'read_source', {
        'id': sources[1],
        'offset': 0,
      }, StopSignal());
      expect(archived.data['text'], contains('anchorconcept'));

      final offline = store.enqueueEvidenceFollowUp(
        id,
        'Use only the uploaded resources.',
        OutputKind.answer,
        share: false,
        notepad: false,
        calculator: false,
      );
      store.transition(offline, RunStatus.review, 'Checkpoint needs attention');
      agent.resume(offline);
      await _waitFor(agent, store, offline, RunStatus.completed);
      expect(store.run(offline)!.spec.webDisabled, isTrue);
      expect(searches, 5);
    },
  );

  test(
    'individual jobs linked from a board stay eligible for the saved batch',
    () {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-board-links-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      const board = 'https://www.golangprojects.com/';
      const posting = '${board}golang-go-job-ab1-Example-Go-Developer.html';
      final source = store.addSource(
        title: 'Go job board',
        origin: board,
        kind: 'web',
        content: 'Open jobs',
      );
      final id = store.enqueue(
        RunSpec(
          objective: 'Find 50 Go jobs',
          sourceIds: [source],
          output: OutputKind.answer,
          provider: const ProviderConfig(),
        ),
      );
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'board-read',
        title: 'Read board',
        detail: '',
        sourceId: source,
        result: {
          'action': 'read_public_result',
          'untrusted_result': {
            'id': source,
            'job_links': [
              {
                'url': posting,
                'title': 'Go developer',
                'excerpt': 'Example · Remote',
              },
              {
                'url': '${board}golang-jobs-list-2.html',
                'title': '2',
                'excerpt': '',
              },
            ],
          },
        },
      );
      expect(jobCandidates(store, store.run(id)!).map((row) => row['url']), [
        posting,
      ]);
    },
  );

  test(
    'a saved-data follow-up resumes web search and rotates sources until 50',
    () async {
      final workspace = Directory.systemTemp.createTempSync('xpozio-rotation-');
      addTearDown(() => workspace.deleteSync(recursive: true));
      final store = Store.open(directory: workspace);
      addTearDown(store.close);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final endpoint = 'http://127.0.0.1:${server.port}';
      store.saveWebServices(WebServices(searxng: endpoint));
      final queries = <Map<String, String>>[];
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/search':
            queries.add(request.uri.queryParameters);
            final index = 9 + queries.length;
            response.write(
              jsonEncode({
                'results': [
                  {
                    'title': 'Golang developer job $index',
                    'url': _url(index),
                    'content': 'Example is hiring a remote Golang developer.',
                  },
                ],
              }),
            );
          case '/api/tags':
            response.write(
              jsonEncode({
                'models': [
                  {'name': 'fixture'},
                ],
              }),
            );
          case '/api/chat':
            final body = object(
              jsonDecode(await utf8.decoder.bind(request).join()),
            );
            final message = object((body['messages'] as List).last);
            final context = object(jsonDecode(message['content'] as String));
            final candidates = (context['untrusted_candidate_jobs'] as List)
                .cast<Json>();
            response.writeln(
              jsonEncode({
                'message': {
                  'content': jsonEncode({
                    'action': recordJobsAction,
                    'arguments': {
                      'listings': [
                        for (final candidate in candidates)
                          {
                            'url': candidate['url'],
                            'title': candidate['title'],
                            'employer': 'Example',
                            'location': 'Remote',
                          },
                      ],
                    },
                  }),
                },
                'done': true,
                'done_reason': 'stop',
              }),
            );
          default:
            response.statusCode = 404;
        }
        await response.close();
      });

      const scope = ResearchRequest(
        ResearchKind.web,
        'golang developer jobs up to 50 of them',
        followPages: true,
      );
      final sources = [
        store.addSource(
          title: 'Pinned notes',
          origin: 'Local notes',
          kind: 'text',
          content: 'Go jobs',
        ),
        for (var number = 1; number < maxRunSources; number++)
          store.addSource(
            title: 'Web search · Golang developer jobs $number',
            origin: 'SearXNG web search',
            kind: 'web',
            content: number > 9
                ? 'Prior results'
                : 'Prior results\n\nGolang developer job $number\njobs.lever.co\n${_url(number)}\nExample · Remote',
          ),
      ];
      final parent = store.enqueue(
        RunSpec(
          objective: 'Find 50 Golang developer jobs',
          sourceIds: sources,
          output: OutputKind.answer,
          provider: ProviderConfig(endpoint: endpoint, model: 'fixture'),
          searchScope: scope,
        ),
      );
      for (final (index, source) in sources.indexed) {
        store.checkpoint(
          id: parent,
          step: index + 1,
          fingerprint: 'initial-$index',
          title: 'Read source',
          detail: '',
          result: {'action': 'read_source'},
          sourceId: source,
        );
      }
      store.transition(parent, RunStatus.review, 'Checkpoint needs attention');
      final id = store.enqueueEvidenceFollowUp(
        parent,
        'This is not up to 50, make it up to 50.',
        OutputKind.answer,
        share: false,
        notepad: false,
        calculator: false,
      );
      final original = store.run(id)!;
      for (var step = 1; step <= 2; step++) {
        final batch = recordJobListings(store, original, {
          'listings': [
            for (final row in jobCandidates(store, original))
              {
                'url': row['url'],
                'title': row['title'],
                'employer': 'Example',
                'location': 'Remote',
              },
          ],
          'skip_urls': [],
        }, 50);
        store.checkpoint(
          id: id,
          step: step,
          fingerprint: 'saved-batch-$step',
          title: 'Job listing batch reviewed',
          detail: '',
          result: {'action': recordJobsAction, 'untrusted_result': batch},
        );
      }
      store.transition(id, RunStatus.review, 'Job listing sources exhausted');
      expect(savedJobListings(store, id), hasLength(9));
      expect(store.run(id)!.spec.webDisabled, isTrue);

      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      agent.resume(id);
      await _waitFor(agent, store, id, RunStatus.completed);
      expect(store.run(id)!.spec.searchScope!.input, scope.input);
      expect(queries, hasLength(41));
      expect(queries.any((query) => query.containsKey('pageno')), isTrue);
      expect(
        queries.every((query) => !query['q']!.contains('up to 50')),
        isTrue,
      );
      expect(store.run(id)!.spec.sourceIds, hasLength(maxRunSources));
      expect(store.run(id)!.spec.sourceIds, contains(sources.first));
      expect(store.run(parent)!.spec.sourceIds, sources);
      expect(
        store.scopedSources(id, includeArchived: true),
        hasLength(sources.length + 41),
      );
      expect(store.artifact(id)!.evidence, hasLength(50));
      expect(
        savedJobListings(store, id).map((row) => row['url']).toSet(),
        hasLength(50),
      );
      expect(store.run(id)!.summary, '50 of 50 job listings collected.');
    },
  );

  test('a 50-job answer accumulates across an action limit and restart', () async {
    final workspace = Directory.systemTemp.createTempSync('xpozio-checkpoint-');
    addTearDown(() => workspace.deleteSync(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seenCounts = <int>[];
    server.listen((request) async {
      final response = request.response;
      if (request.uri.path == '/api/tags') {
        response.write(
          jsonEncode({
            'models': [
              {'name': 'fixture'},
            ],
          }),
        );
      } else {
        final body = object(
          jsonDecode(await utf8.decoder.bind(request).join()),
        );
        final message = object((body['messages'] as List).last);
        final context = object(jsonDecode(message['content'] as String));
        seenCounts.add(context['job_listings_saved'] as int);
        final candidates = (context['untrusted_candidate_jobs'] as List)
            .cast<Json>();
        response.writeln(
          jsonEncode({
            'message': {
              'content': jsonEncode({
                'action': recordJobsAction,
                'arguments': {
                  'listings': [
                    for (final candidate in candidates)
                      {
                        'url': candidate['url'],
                        'title': candidate['title'],
                        'employer': 'Example',
                        'location': 'Remote',
                      },
                  ],
                  'skip_urls': [],
                },
              }),
            },
            'done': true,
            'done_reason': 'stop',
          }),
        );
      }
      await response.close();
    });

    var store = Store.open(directory: workspace);
    var agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
    addTearDown(() async {
      await agent.close();
      store.close();
    });
    final source = store.addSource(
      title: 'Web search · Go developer jobs',
      origin: 'SearXNG web search',
      kind: 'web',
      content: [
        'Saved search results',
        'General jobs page\nexample.com\nhttps://example.com/jobs/search\nJob board',
        'Go developer 1\njobs.lever.co\n${_url(1)}\nExample · Remote',
        'Go developer 1\njobs.lever.co\n${_url(1)}/apply?utm_source=feed\nExample · Remote',
        for (var index = 2; index <= 51; index++)
          'Go developer $index\njobs.lever.co\n${_url(index)}\nExample · Remote',
      ].join('\n\n'),
    );
    final id = store.enqueue(
      RunSpec(
        objective: 'Find 50 Go developer jobs',
        sourceIds: [source],
        output: OutputKind.answer,
        provider: ProviderConfig(
          endpoint: 'http://127.0.0.1:${server.port}',
          model: 'fixture',
        ),
        maxSteps: 4,
        webDisabled: true,
      ),
    );
    store.checkpoint(
      id: id,
      step: 1,
      fingerprint: 'fixture-source',
      title: 'Read source',
      detail: '',
      result: {'action': 'read_source'},
      sourceId: source,
    );
    expect(
      () => recordJobListings(store, store.run(id)!, {
        'listings': [
          {
            'url': 'https://jobs.lever.co/example/invented',
            'title': 'Invented',
            'employer': 'Example',
            'location': 'Remote',
          },
        ],
        'skip_urls': [],
      }, 50),
      throwsFormatException,
    );
    expect(
      recordJobListings(store, store.run(id)!, {
        'listings': [],
        'skip_urls': [_url(1), _url(1)],
      }, 50)['reviewed'],
      hasLength(1),
    );

    agent.wake();
    await _waitFor(agent, store, id, RunStatus.review);
    expect(savedJobListings(store, id), hasLength(24));
    expect(workingReport(store, store.run(id)!)!.body, contains('24 of 50'));
    await agent.close();
    store.close();

    store = Store.open(directory: workspace);
    agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
    expect(agent.canResume(store.run(id)!), isTrue);
    agent.resume(id);
    await _waitFor(agent, store, id, RunStatus.completed);
    expect(seenCounts, [0, 8, 16, 24, 32, 40, 48]);
    final jobs = savedJobListings(store, id);
    expect(jobs.map((job) => job['url']).toSet(), hasLength(50));
    expect(jobs.map((job) => job['url']), isNot(contains(_url(51))));
    expect(store.artifact(id)!.body, contains('50. [Go developer 50]'));
    expect(store.run(id)!.summary, '50 of 50 job listings collected.');

    agent.sendDirection(id, 'Make it up to 52.');
    await _waitFor(agent, store, id, RunStatus.review);
    expect(savedJobListings(store, id), hasLength(51));
    expect(store.run(id)!.summary, contains('51 of 52'));
    agent.wrapUp(id);
    await _waitFor(agent, store, id, RunStatus.completed);
    expect(
      store.run(id)!.summary,
      '51 of 52 job listings collected. 1 still missing.',
    );
    expect(store.artifact(id)!.body, contains('51. [Go developer 51]'));
  });

  test(
    'directions retain the prior draft and can set a target on an old search',
    () async {
      final workspace = Directory.systemTemp.createTempSync(
        'xpozio-direction-',
      );
      final store = Store.open(directory: workspace);
      addTearDown(() {
        store.close();
        workspace.deleteSync(recursive: true);
      });
      final source = store.addSource(
        title: 'Web search · Go jobs',
        origin: 'SearXNG web search',
        kind: 'web',
        content: 'Previous results',
      );
      final id = store.enqueue(
        RunSpec(
          objective: 'Find Go developer jobs',
          sourceIds: [source],
          output: OutputKind.answer,
          provider: const ProviderConfig(),
        ),
      );
      store.checkpoint(
        id: id,
        step: 1,
        fingerprint: 'fixture-source',
        title: 'Read source',
        detail: '',
        result: {'action': 'read_source'},
        sourceId: source,
      );
      final gateway = Gateway(store);
      final first = await gateway.invoke(store.run(id)!, draftTool.id, {
        'title': 'Draft',
        'body': 'First findings',
        'source_ids': [source],
      }, StopSignal());
      store.checkpoint(
        id: id,
        step: 2,
        fingerprint: 'first-draft',
        title: first.title,
        detail: first.detail,
        result: {'action': draftTool.id, 'untrusted_result': first.data},
      );
      final appended = await gateway.invoke(store.run(id)!, draftTool.id, {
        'title': 'More findings',
        'body': 'Second findings',
        'source_ids': [source],
        'append': true,
      }, StopSignal());
      expect(
        appended.data['body'],
        allOf(contains('First findings'), contains('Second findings')),
      );
      store.transition(id, RunStatus.review, 'Checkpoint needs attention');
      store.queueRunDirection(id, 'Make it up to 50.', writeReport: false);
      expect(store.run(id)!.status, RunStatus.queued);
      expect(store.run(id)!.step, 2);
      expect(jobListingTarget(store, store.run(id)!), 50);
      expect(
        workerDraft(store.observations(id))!.body,
        contains('First findings'),
      );

      final agent = AgentRuntime(store, onChange: () {}, onNotice: fail);
      addTearDown(agent.close);
      agent.wrapUp(id);
      await _waitFor(agent, store, id, RunStatus.completed);
      expect(
        store.run(id)!.summary,
        '0 of 50 job listings collected. 50 still missing.',
      );
    },
  );
}

Future<void> _waitFor(
  AgentRuntime agent,
  Store store,
  String id,
  RunStatus expected,
) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 25)) {
    if (agent.activeId == null && store.run(id)!.status != RunStatus.queued) {
      break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  final run = store.run(id)!;
  expect(
    run.status,
    expected,
    reason: [
      run.spec.objective,
      run.summary,
      for (final event in store.events(id).reversed.take(8))
        '${event.title} · ${event.detail}',
    ].join('\n'),
  );
}

class _DefaultLookupFixture extends Gateway {
  _DefaultLookupFixture(super.store);

  @override
  Future<SourceInput> collectRunResearch(
    ResearchRequest research,
    StopSignal signal, {
    required bool jobListings,
  }) async {
    if (research.input == 'park walkway maintenance') {
      throw const RequestFailure('Search provider unavailable.');
    }
    return super.collectRunResearch(research, signal, jobListings: jobListings);
  }
}

class _PublisherFixture extends Gateway {
  _PublisherFixture(super.store);

  final opened = <String>[];

  @override
  Future<ToolResult> invoke(
    RunRecord run,
    String name,
    Json arguments,
    StopSignal signal,
  ) async {
    if (name != readPublicResultTool.id) {
      return super.invoke(run, name, arguments, signal);
    }
    final url = arguments['url'] as String;
    expect(availablePublicResults(run), contains(url));
    signal.check();
    opened.add(url);
    return ToolResult(
      'Read public result',
      url,
      {'url': url},
      collected: SourceInput(
        'Canopy data from ${Uri.parse(url).host}',
        url,
        'web',
        'Canopy measurements, methodology, and the conditions under which the data were gathered.',
      ),
    );
  }
}
