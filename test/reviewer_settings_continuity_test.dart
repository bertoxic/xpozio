import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xpozio/src/core/runtime.dart';
import 'package:xpozio/src/core/store.dart';
import 'package:xpozio/src/core/types.dart';

void main() {
  test(
    'changing Settings replaces an in-flight reviewer for the same draft',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-reviewer-switch-',
      );
      final store = Store.open(directory: directory);
      final oldStarted = Completer<void>();
      final releaseOld = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final endpoint = 'http://127.0.0.1:${server.port}';
      final completed = Completer<void>();
      String? id;
      final agent = AgentRuntime(
        store,
        onChange: () {
          if (id != null &&
              store.run(id)?.status == RunStatus.answered &&
              !completed.isCompleted) {
            completed.complete();
          }
        },
        onNotice: fail,
      );
      addTearDown(() async {
        if (!releaseOld.isCompleted) releaseOld.complete();
        await agent.close();
        await server.close(force: true);
        store.close();
        directory.deleteSync(recursive: true);
      });
      final reviewed = <String>[];
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/tags' ||
            request.uri.path == '/api/show') {
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({
              'capabilities': ['completion'],
              'models': [
                {'name': 'worker'},
              ],
            }),
          );
        } else {
          final input = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final model = input['model'] as String;
          if (model != 'worker') reviewed.add(model);
          if (model == 'old-reviewer') {
            response.bufferOutput = false;
            response.headers.contentType = ContentType(
              'application',
              'x-ndjson',
            );
            await response.flush();
            oldStarted.complete();
            await releaseOld.future;
          } else {
            final result = model == 'worker'
                ? {
                    'action': 'finish',
                    'arguments': {
                      'message': 'Plant the maple near the path.',
                      'source_ids': [],
                    },
                  }
                : {
                    'decision': 'accept',
                    'feedback': 'The new reviewer approved the full answer.',
                  };
            response.headers.contentType = ContentType(
              'application',
              'x-ndjson',
            );
            response.writeln(
              jsonEncode({
                'message': {'content': jsonEncode(result)},
                'done': true,
              }),
            );
          }
        }
        await response.close();
      });

      ReviewerConfig reviewWith(String model) => ReviewerConfig(
        provider: ProviderConfig(endpoint: endpoint, model: model),
      );
      final worker = ProviderConfig(endpoint: endpoint, model: 'worker');
      agent.saveReviewerSettings(reviewWith('old-reviewer'));
      id = agent.submit(
        RunSpec(
          objective: 'Write a short gardening tip.',
          sourceIds: const [],
          output: OutputKind.answer,
          provider: worker,
          reviewer: store.reviewerConfig,
          webDisabled: true,
        ),
      );
      await oldStarted.future.timeout(const Duration(seconds: 8));
      final snapshot = store.run(id)!;
      expect(agent.saveReviewerSettings(reviewWith('new-reviewer')).updated, 1);
      // An old snapshot from a completed tool call must not restore its reviewer.
      expect(
        store.grantResearchActions(snapshot).spec.reviewer?.provider.model,
        'new-reviewer',
      );
      await completed.future.timeout(const Duration(seconds: 8));
      expect(reviewed, ['old-reviewer', 'new-reviewer']);
      expect(
        store.reviewerResults(id, phase: 'draft').single['feedback'],
        'The new reviewer approved the full answer.',
      );
      expect(store.run(id)!.summary, 'Plant the maple near the path.');
    },
  );

  test(
    'remote reviewer changes require approval for the specific previous run',
    () {
      final directory = Directory.systemTemp.createTempSync(
        'xpozio-reviewer-approval-',
      );
      final store = Store.open(directory: directory);
      addTearDown(() {
        store.close();
        directory.deleteSync(recursive: true);
      });
      const old = ReviewerConfig(provider: ProviderConfig(model: 'old'));
      const remote = ReviewerConfig(
        provider: ProviderConfig(
          kind: ProviderKind.compatible,
          endpoint: 'https://example.com/v1',
          model: 'new',
        ),
      );
      String enqueue() => store.enqueue(
        const RunSpec(
          objective: 'Write a gardening tip.',
          sourceIds: [],
          output: OutputKind.answer,
          provider: ProviderConfig(),
          reviewer: old,
        ),
      );
      final paused = enqueue();
      final waiting = enqueue();
      final answered = enqueue();
      store.transition(paused, RunStatus.paused, 'Paused');
      store.transition(waiting, RunStatus.waitingInput, 'Waiting');
      store.transition(answered, RunStatus.answered, 'Answered');
      expect(store.saveReviewer(remote), (updated: 0, approvalNeeded: 2));
      expect(store.saveReviewer(remote, approvedRun: paused), (
        updated: 1,
        approvalNeeded: 1,
      ));
      expect(store.run(paused)!.spec.share, isTrue);
      expect(store.run(paused)!.spec.reviewer?.provider.model, 'new');
      expect(store.run(waiting)!.spec.reviewer?.provider.model, 'old');
      expect(store.saveReviewer(null), (updated: 2, approvalNeeded: 0));
      expect(store.run(waiting)!.spec.reviewer, isNull);
      expect(store.run(paused)!.spec.reviewer, isNull);
      expect(store.run(answered)!.spec.reviewer?.provider.model, 'old');
    },
  );
}
