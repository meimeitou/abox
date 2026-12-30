import 'dart:convert';
import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test(
    'batch, provider edits, overrides and windows survive SQLite reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-catalog-');
      addTearDown(() => root.delete(recursive: true));
      Future<Conversations> open() async {
        final b = Conversations(
          file: File('${root.path}/conversations.sqlite3'),
          factory: databaseFactoryFfi,
        );
        addTearDown(b.dispose);
        await b.load();
        expect(b.warning, isNull);
        return b;
      }

      const base = 'https://example.org/v1';
      final b = await open();
      final one = Profile('A', base, 'a');
      final two = Profile(
        'B',
        base,
        'b',
        providerId: one.id,
        overrideApi: ModelApi.responses,
        window: 524288,
      );
      await b.addModels([one, two], 'local-test');
      await expectLater(b.addModels([two], ''), throwsStateError);
      expect(b.profiles, hasLength(2));
      b.select(two);
      await b.put(
        Profile(
          'A',
          base,
          'a',
          id: one.id,
          providerApi: ModelApi.anthropic,
          providerLabel: 'New',
        ),
        '',
        previous: one,
        activate: false,
      );
      expect(b.selected?.id, two.id);
      final next = await open();
      expect(next.find(one.id)!.api, ModelApi.anthropic);
      final model = next.find(two.id)!;
      expect(model.service, 'New');
      expect(model.providerApi, ModelApi.anthropic);
      expect(model.api, ModelApi.responses);
      expect(next.modelArgs(model, 'test'), {
        'url': base,
        'key': 'test',
        'name': 'b',
        'protocol': 'responses',
        'window': 524288,
      });
      expect(next.find(one.id)!.window, 262144);
      expect(next.find(one.id)!.toJson(), containsPair('window_size', 262144));
      for (final key in ['provider_api', 'window_size']) {
        expect(
          () => Profile.read(model.toJson()..remove(key)),
          throwsFormatException,
        );
      }
      for (final n in Profile.windows.keys) {
        expect(Profile.read({...model.toJson(), 'window_size': n}).window, n);
      }
      expect(
        () => Profile.read({...model.toJson(), 'override_api': 'unknown'}),
        throwsFormatException,
      );
    },
  );
  for (final api in ModelApi.values) {
    test(
      '${api.name} catalog auth, deduplication, probe and forbidden response',
      () async {
        final srv = await HttpServer.bind('127.0.0.1', 0);
        addTearDown(() => srv.close(force: true));
        final client = ModelEndpoint(
          'http://127.0.0.1:${srv.port}/v1',
          'abox-loopback',
          api,
        );
        srv.listen((r) async {
          final res = r.response;
          if (api == ModelApi.anthropic) {
            expect(r.headers.value('x-api-key'), 'abox-loopback');
            expect(r.headers.value('anthropic-version'), '2023-06-01');
          } else {
            expect(r.headers.value('authorization'), 'Bearer abox-loopback');
          }
          if (r.method == 'GET') {
            expect(r.uri.path, '/v1/models');
            res.write('{"data":[{"id":"z"},{"id":"a"},{"id":"a"}]}');
          } else {
            expect(r.uri.path, '/v1/${api.path}');
            final body = jsonDecode(await utf8.decoder.bind(r).join());
            expect(body['stream'], false);
            expect(
              body.containsKey(
                api == ModelApi.responses ? 'input' : 'messages',
              ),
              true,
            );
            if (body['model'] == 'z') {
              res.statusCode = 403;
            } else {
              res.write(switch (api) {
                ModelApi.anthropic =>
                  '{"content":[{"type":"text","text":"OK"}]}',
                ModelApi.chat => '{"choices":[{"message":{"content":"OK"}}]}',
                ModelApi.responses =>
                  '{"output":[{"type":"message","content":[{"text":"OK"}]}]}',
              });
            }
          }
          await res.close();
        });
        expect(await client.list(), ['a', 'z']);
        expect(await client.check('a'), '可用');
        expect(await client.check('z'), '无权限');
      },
    );
  }
}
