// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:convert';
import 'dart:io';

import 'package:google_cloud_firestore/google_cloud_firestore.dart';
import 'package:test/test.dart';

const _now = '2026-01-01T00:00:00.000000Z';
final _transaction = base64Encode([1, 2, 3]);

void main() {
  group('errors of streaming reads', () {
    HttpServer? server;
    Firestore? firestore;
    late List<String> calls;

    /// Serves the RPCs of a transaction. [aborted] answers its first call with
    /// 409 ABORTED, as Firestore does under contention: a streaming RPC sends
    /// its error as a JSON array. Returns the Firestore that talks to it.
    Future<Firestore> serve(String aborted) async {
      final bound = server = await HttpServer.bind('localhost', 0);
      bound.listen((request) async {
        await request.drain<void>();
        final method = request.uri.path.split(':').last;
        final first = !calls.contains(method);
        calls.add(method);
        final response = request.response
          ..headers.contentType = ContentType.json;
        if (method == aborted && first) {
          response
            ..statusCode = 409
            ..write(
              jsonEncode([
                {
                  'error': {
                    'code': 409,
                    'message': 'Aborted due to cross-transaction contention.',
                    'status': 'ABORTED',
                  },
                },
              ]),
            );
        } else {
          response.write(
            jsonEncode(switch (method) {
              'batchGet' => [
                {
                  'transaction': _transaction,
                  'readTime': _now,
                  'missing':
                      'projects/test-project/databases/(default)/documents/c/d',
                },
              ],
              'runQuery' || 'runAggregationQuery' => [
                {'transaction': _transaction, 'readTime': _now},
              ],
              'commit' => {'commitTime': _now},
              _ => <String, Object?>{},
            }),
          );
        }
        await response.close();
      });
      return firestore = Firestore(
        settings: Settings(
          projectId: 'test-project',
          environmentOverride: {
            'FIRESTORE_EMULATOR_HOST': 'localhost:${bound.port}',
          },
        ),
      );
    }

    setUp(() => calls = []);

    tearDown(() async {
      await firestore?.terminate();
      await server?.close(force: true);
    });

    test('are thrown as FirestoreException', () async {
      final db = await serve('runQuery');

      await expectLater(
        db.collection('c').get(),
        throwsA(
          isA<FirestoreException>().having(
            (e) => e.errorCode,
            'errorCode',
            FirestoreClientErrorCode.aborted,
          ),
        ),
      );
    });

    for (final (rpc, read)
        in <(String, Future<void> Function(Transaction tx, Firestore db))>[
          ('batchGet', (tx, db) => tx.get(db.doc('c/d'))),
          ('runQuery', (tx, db) => tx.getQuery(db.collection('c'))),
          (
            'runAggregationQuery',
            (tx, db) => tx.getAggregateQuery(db.collection('c').count()),
          ),
        ]) {
      test('retry the transaction when its $rpc read is aborted', () async {
        final db = await serve(rpc);
        var attempts = 0;

        final result = await db.runTransaction((tx) async {
          attempts++;
          await read(tx, db);
          tx.set(db.doc('c/e'), {'value': 1});
          return 'done';
        });

        expect(result, 'done');
        expect(attempts, 2);
        expect(calls, [rpc, rpc, 'commit']);
      });
    }
  });
}
