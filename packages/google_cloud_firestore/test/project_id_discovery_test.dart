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

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:google_cloud_firestore/google_cloud_firestore.dart';
import 'package:google_cloud_firestore/src/firestore_http_client.dart';
import 'package:google_cloud_firestore_v1/firestore.dart' as firestore_v1;
import 'package:google_cloud_firestore_v1/testing.dart';
import 'package:google_cloud_protobuf/protobuf.dart' as protobuf_v1;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

class MockFirestoreHttpClient extends Mock implements FirestoreHttpClient {}

const _projectId = 'async-project';
const _database = 'projects/$_projectId/databases/(default)';
const _documents = '$_database/documents';

firestore_v1.CommitResponse _commitResponse() => firestore_v1.CommitResponse(
  writeResults: [firestore_v1.WriteResult()],
  commitTime: protobuf_v1.WktTimestamp(seconds: 1),
);

void main() {
  // A fresh instance whose project ID only the async strategies (gcloud CLI,
  // metadata server) can find: nothing in settings, credentials or env.
  group('project ID found only asynchronously', () {
    late MockFirestoreHttpClient client;
    late Firestore firestore;
    String? resolved;

    setUp(() {
      resolved = null;
      client = MockFirestoreHttpClient();
      when(() => client.cachedProjectId).thenAnswer((_) => resolved);
      when(() => client.getProjectId()).thenAnswer((_) => resolved);
      when(
        () => client.resolveProjectId(),
      ).thenAnswer((_) async => resolved = _projectId);

      firestore = Firestore.internal(client: client);
    });

    void stubApi<R>(firestore_v1.Firestore api) {
      when(() => client.v1<R>(any())).thenAnswer((invocation) async {
        final fn =
            invocation.positionalArguments[0]
                as Future<R> Function(firestore_v1.Firestore, String);
        return fn(api, await client.resolveProjectId());
      });
    }

    test('projectId throws before discovery', () {
      expect(() => firestore.projectId, throwsStateError);
    });

    test('WriteBatch.commit() resolves it before building writes', () async {
      firestore_v1.CommitRequest? sent;
      stubApi<firestore_v1.CommitResponse>(
        FakeFirestore(
          commit: (request, {retry, timeout}) async {
            sent = request;
            return _commitResponse();
          },
        ),
      );

      await (firestore.batch()..delete(firestore.doc('col/doc'))).commit();

      expect(sent!.database, _database);
      expect(sent!.writes.single.delete, '$_documents/col/doc');
      expect(firestore.projectId, _projectId);
    });

    test(
      'a DocumentReference field value serializes after discovery',
      () async {
        firestore_v1.CommitRequest? sent;
        stubApi<firestore_v1.CommitResponse>(
          FakeFirestore(
            commit: (request, {retry, timeout}) async {
              sent = request;
              return _commitResponse();
            },
          ),
        );

        await firestore.doc('col/a').set({'ref': firestore.doc('col/b')});

        final write = sent!.writes.single;
        expect(write.update!.name, '$_documents/col/a');
        expect(
          write.update!.fields['ref']!.referenceValue,
          '$_documents/col/b',
        );
      },
    );

    test('DocumentReference.get() resolves it before batchGet', () async {
      firestore_v1.BatchGetDocumentsRequest? sent;
      stubApi<Stream<firestore_v1.BatchGetDocumentsResponse>>(
        FakeFirestore(
          batchGetDocuments: (request, {retry, timeout, streamWaitTimeout}) {
            sent = request;
            return Stream.value(
              firestore_v1.BatchGetDocumentsResponse(
                missing: '$_documents/col/doc',
                readTime: protobuf_v1.WktTimestamp(seconds: 1),
              ),
            );
          },
        ),
      );

      final snapshot = await firestore.doc('col/doc').get();

      expect(snapshot.exists, isFalse);
      expect(sent!.database, _database);
      expect(sent!.documents, ['$_documents/col/doc']);
    });

    test('Query.get() resolves it before building the parent', () async {
      firestore_v1.RunQueryRequest? sent;
      stubApi<Stream<firestore_v1.RunQueryResponse>>(
        FakeFirestore(
          runQuery: (request, {retry, timeout, streamWaitTimeout}) {
            sent = request;
            return Stream.value(
              firestore_v1.RunQueryResponse(
                readTime: protobuf_v1.WktTimestamp(seconds: 1),
              ),
            );
          },
        ),
      );

      await firestore.collection('col').get();

      expect(sent!.parent, _documents);
    });

    test(
      'AggregateQuery.get() resolves it before building the parent',
      () async {
        firestore_v1.RunAggregationQueryRequest? sent;
        stubApi<Stream<firestore_v1.RunAggregationQueryResponse>>(
          FakeFirestore(
            runAggregationQuery:
                (request, {retry, timeout, streamWaitTimeout}) {
                  sent = request;
                  return Stream.value(
                    firestore_v1.RunAggregationQueryResponse(
                      result: firestore_v1.AggregationResult(
                        aggregateFields: {
                          'count': firestore_v1.Value(integerValue: 3),
                        },
                      ),
                    ),
                  );
                },
          ),
        );

        final snapshot = await firestore.collection('col').count().get();

        expect(snapshot.count, 3);
        expect(sent!.parent, _documents);
      },
    );

    test(
      'CollectionGroup.getPartitions() resolves it before the request',
      () async {
        firestore_v1.PartitionQueryRequest? sent;
        stubApi<firestore_v1.PartitionQueryResponse>(
          FakeFirestore(
            partitionQuery: (request, {retry, timeout}) async {
              sent = request;
              return firestore_v1.PartitionQueryResponse();
            },
          ),
        );

        await firestore.collectionGroup('col').getPartitions(2).toList();

        expect(sent!.parent, _documents);
      },
    );

    test(
      'AggregateQuery.explain() resolves it before building the parent',
      () async {
        firestore_v1.RunAggregationQueryRequest? sent;
        stubApi<Stream<firestore_v1.RunAggregationQueryResponse>>(
          FakeFirestore(
            runAggregationQuery:
                (request, {retry, timeout, streamWaitTimeout}) {
                  sent = request;
                  return Stream.value(
                    firestore_v1.RunAggregationQueryResponse(
                      explainMetrics: firestore_v1.ExplainMetrics(
                        planSummary: firestore_v1.PlanSummary(),
                      ),
                    ),
                  );
                },
          ),
        );

        await firestore.collection('col').count().explain();

        expect(sent!.parent, _documents);
      },
    );

    test('runTransaction() resolves it for reads and the commit', () async {
      firestore_v1.BatchGetDocumentsRequest? read;
      firestore_v1.CommitRequest? committed;
      final api = FakeFirestore(
        batchGetDocuments: (request, {retry, timeout, streamWaitTimeout}) {
          read = request;
          return Stream.value(
            firestore_v1.BatchGetDocumentsResponse(
              transaction: Uint8List.fromList([1, 2, 3]),
              missing: '$_documents/col/doc',
              readTime: protobuf_v1.WktTimestamp(seconds: 1),
            ),
          );
        },
        commit: (request, {retry, timeout}) async {
          committed = request;
          return _commitResponse();
        },
      );
      stubApi<Stream<firestore_v1.BatchGetDocumentsResponse>>(api);
      stubApi<firestore_v1.CommitResponse>(api);

      await firestore.runTransaction((transaction) async {
        final ref = firestore.doc('col/doc');
        await transaction.get(ref);
        transaction.set(ref, {'n': 1});
      });

      expect(read!.documents, ['$_documents/col/doc']);
      expect(committed!.database, _database);
      expect(committed!.writes.single.update!.name, '$_documents/col/doc');
    });

    test('Pipeline createFrom() encodes reference filters lazily', () async {
      firestore_v1.ExecutePipelineRequest? sent;
      stubApi<Stream<firestore_v1.ExecutePipelineResponse>>(
        FakeFirestore(
          executePipeline: (request, {retry, timeout, streamWaitTimeout}) {
            sent = request;
            return Stream.value(firestore_v1.ExecutePipelineResponse());
          },
        ),
      );

      final pipeline = firestore.pipeline().createFrom(
        firestore
            .collection('col')
            .where('owner', WhereFilter.equal, firestore.doc('u/1'))
            .where('friend', WhereFilter.isIn, [firestore.doc('u/2')]),
      );
      expect(resolved, isNull);

      await pipeline.execute();

      final encoded = sent!.toJson().toString();
      expect(encoded, contains('$_documents/u/1'));
      expect(encoded, contains('$_documents/u/2'));
    });

    test('cursor equality does not need the project ID', () {
      Query<DocumentData> startAt(List<Object?> values) =>
          firestore.collection('col').orderBy('a').startAt(values);

      expect(startAt([firestore.doc('col/a')]), isNot(startAt(['col/a'])));
      expect(startAt([firestore.doc('col/a')]), isNot(startAt([null])));
      expect(
        startAt([
          {'r': firestore.doc('col/a')},
        ]),
        isNot(
          startAt([
            {'r': 1},
          ]),
        ),
      );
      expect({
        startAt([firestore.doc('col/a')]),
        startAt(['col/a']),
      }, hasLength(2));
      expect(resolved, isNull);
    });

    test('Query cursors encode reference values lazily', () async {
      firestore_v1.RunQueryRequest? sent;
      stubApi<Stream<firestore_v1.RunQueryResponse>>(
        FakeFirestore(
          runQuery: (request) {
            sent = request;
            return Stream.value(
              firestore_v1.RunQueryResponse(
                readTime: protobuf_v1.Timestamp(seconds: 1),
              ),
            );
          },
        ),
      );

      final query = firestore
          .collection('col')
          .orderBy(FieldPath.documentId)
          .startAt([firestore.doc('col/a')])
          .endBefore([firestore.doc('col/z')]);
      expect(resolved, isNull);
      expect(
        query,
        firestore
            .collection('col')
            .orderBy(FieldPath.documentId)
            .startAt([firestore.doc('col/a')])
            .endBefore([firestore.doc('col/z')]),
      );

      await query.get();

      final structuredQuery = sent!.structuredQuery!;
      expect(
        structuredQuery.startAt!.values.single.referenceValue,
        '$_documents/col/a',
      );
      expect(
        structuredQuery.endAt!.values.single.referenceValue,
        '$_documents/col/z',
      );
    });

    test('Pipeline createFrom() encodes cursor references lazily', () async {
      firestore_v1.ExecutePipelineRequest? sent;
      stubApi<Stream<firestore_v1.ExecutePipelineResponse>>(
        FakeFirestore(
          executePipeline: (request) {
            sent = request;
            return Stream.value(firestore_v1.ExecutePipelineResponse());
          },
        ),
      );

      final pipeline = firestore.pipeline().createFrom(
        firestore.collection('col').orderBy(FieldPath.documentId).startAfter([
          firestore.doc('col/a'),
        ]),
      );
      expect(resolved, isNull);

      await pipeline.execute();

      expect(sent!.toJson().toString(), contains('$_documents/col/a'));
    });

    test('a failed discovery rejects the call without a request', () async {
      when(
        () => client.resolveProjectId(),
      ).thenAnswer((_) async => throw StateError('metadata server down'));

      await expectLater(
        (firestore.batch()..delete(firestore.doc('col/doc'))).commit(),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        firestore.doc('col/doc').get(),
        throwsA(isA<StateError>()),
      );
      verifyNever(() => client.v1<Object?>(any()));
    });

    test('a reset() during discovery does not change the commit', () async {
      final discovery = Completer<String>();
      when(
        () => client.resolveProjectId(),
      ).thenAnswer((_) => discovery.future.then((id) => resolved = id));
      firestore_v1.CommitRequest? sent;
      stubApi<firestore_v1.CommitResponse>(
        FakeFirestore(
          commit: (request, {retry, timeout}) async {
            sent = request;
            return _commitResponse();
          },
        ),
      );

      final batch = firestore.batch()..delete(firestore.doc('col/doc'));
      final commit = batch.commit();
      batch
        ..reset()
        ..delete(firestore.doc('col/other'));
      discovery.complete(_projectId);
      await commit;

      expect(sent!.writes.single.delete, '$_documents/col/doc');
    });

    test('getAll() reads the list as it was when called', () async {
      final discovery = Completer<String>();
      when(
        () => client.resolveProjectId(),
      ).thenAnswer((_) => discovery.future.then((id) => resolved = id));
      firestore_v1.BatchGetDocumentsRequest? sent;
      stubApi<Stream<firestore_v1.BatchGetDocumentsResponse>>(
        FakeFirestore(
          batchGetDocuments: (request, {retry, timeout, streamWaitTimeout}) {
            sent = request;
            return Stream.fromIterable([
              for (final name in request.documents)
                firestore_v1.BatchGetDocumentsResponse(
                  missing: name,
                  readTime: protobuf_v1.WktTimestamp(seconds: 1),
                ),
            ]);
          },
        ),
      );

      final refs = [firestore.doc('col/a'), firestore.doc('col/b')];
      final results = firestore.getAll(refs);
      refs
        ..clear()
        ..add(firestore.doc('col/other'));
      discovery.complete(_projectId);

      expect((await results).map((s) => s.id), ['a', 'b']);
      expect(sent!.documents, ['$_documents/col/a', '$_documents/col/b']);
    });

    // These build their requests inside `_firestoreClient.v1`, after the
    // client has resolved the project ID, so they need no guard of their own.
    test('Query.explain() works before discovery', () async {
      firestore_v1.RunQueryRequest? sent;
      stubApi<Stream<firestore_v1.RunQueryResponse>>(
        FakeFirestore(
          runQuery: (request, {retry, timeout, streamWaitTimeout}) {
            sent = request;
            return Stream.value(
              firestore_v1.RunQueryResponse(
                explainMetrics: firestore_v1.ExplainMetrics(
                  planSummary: firestore_v1.PlanSummary(),
                ),
              ),
            );
          },
        ),
      );

      await firestore.collection('col').explain();

      expect(sent!.parent, _documents);
    });

    test('VectorQuery.get() works before discovery', () async {
      firestore_v1.RunQueryRequest? sent;
      stubApi<Stream<firestore_v1.RunQueryResponse>>(
        FakeFirestore(
          runQuery: (request, {retry, timeout, streamWaitTimeout}) {
            sent = request;
            return Stream.value(
              firestore_v1.RunQueryResponse(
                readTime: protobuf_v1.WktTimestamp(seconds: 1),
              ),
            );
          },
        ),
      );

      await firestore
          .collection('col')
          .findNearest(
            vectorField: 'embedding',
            queryVector: <double>[1, 2],
            limit: 1,
            distanceMeasure: DistanceMeasure.euclidean,
          )
          .get();

      expect(sent!.parent, _documents);
    });

    test('Firestore.listCollections() works before discovery', () async {
      firestore_v1.ListCollectionIdsRequest? sent;
      stubApi<firestore_v1.ListCollectionIdsResponse>(
        FakeFirestore(
          listCollectionIds: (request, {retry, timeout}) async {
            sent = request;
            return firestore_v1.ListCollectionIdsResponse(
              collectionIds: ['col'],
            );
          },
        ),
      );

      final collections = await firestore.listCollections();

      expect(collections.single.id, 'col');
      expect(sent!.parent, _documents);
    });

    test('BulkWriter works before discovery', () async {
      firestore_v1.BatchWriteRequest? sent;
      stubApi<firestore_v1.BatchWriteResponse>(
        FakeFirestore(
          batchWrite: (request, {retry, timeout}) async {
            sent = request;
            return firestore_v1.BatchWriteResponse(
              writeResults: [
                firestore_v1.WriteResult(
                  updateTime: protobuf_v1.WktTimestamp(seconds: 1),
                ),
              ],
            );
          },
        ),
      );

      final writer = firestore.bulkWriter();
      final write = writer.delete(firestore.doc('col/doc'));
      await writer.close();
      await write;

      expect(sent!.database, _database);
      expect(sent!.writes.single.delete, '$_documents/col/doc');
    });
  });

  group('project ID already known', () {
    test('WriteBatch.commit() builds its request synchronously', () async {
      final client = MockFirestoreHttpClient();
      when(() => client.cachedProjectId).thenReturn(_projectId);
      final firestore = Firestore.internal(client: client);

      firestore_v1.CommitRequest? sent;
      when(() => client.v1<firestore_v1.CommitResponse>(any())).thenAnswer((
        invocation,
      ) async {
        final fn =
            invocation.positionalArguments[0]
                as Future<firestore_v1.CommitResponse> Function(
                  firestore_v1.Firestore,
                  String,
                );
        return fn(
          FakeFirestore(
            commit: (request, {retry, timeout}) async {
              sent = request;
              return _commitResponse();
            },
          ),
          _projectId,
        );
      });

      final batch = firestore.batch()..delete(firestore.doc('col/doc'));
      final commit = batch.commit();
      // Changes after commit() returns must not reach the sent request.
      batch.reset();
      await commit;

      expect(sent!.writes, hasLength(1));
    });
  });

  group('Firestore with the real FirestoreHttpClient', () {
    late HttpServer server;
    final paths = <String>[];

    setUp(() async {
      paths.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        paths.add(request.uri.path);
        await request.drain<void>();
        request.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'writeResults': [<String, Object?>{}],
              'commitTime': '2026-01-01T00:00:00Z',
            }),
          );
        await request.response.close();
      });
    });

    tearDown(() => server.close(force: true));

    test('discovers the project ID once for concurrent requests', () async {
      var calls = 0;
      final discovery = Completer<String>();
      final firestore = Firestore.internal(
        client: FirestoreHttpClient(
          credential: Credential.fromApplicationDefaultCredentials(),
          settings: Settings(
            environmentOverride: {
              'FIRESTORE_EMULATOR_HOST': '127.0.0.1:${server.port}',
            },
          ),
          computeProjectId: () {
            calls++;
            return discovery.future;
          },
        ),
      );
      addTearDown(firestore.terminate);

      final commits = Future.wait([
        (firestore.batch()..delete(firestore.doc('col/a'))).commit(),
        (firestore.batch()..delete(firestore.doc('col/b'))).commit(),
      ]);
      discovery.complete(_projectId);
      await commits;

      expect(calls, 1);
      expect(firestore.projectId, _projectId);
      expect(paths, everyElement(startsWith('/v1/$_documents:commit')));
      expect(paths, hasLength(2));
    });
  });

  group('FirestoreHttpClient.resolveProjectId()', () {
    // An empty override keeps the real environment and credentials file out of
    // the synchronous lookup.
    const settings = Settings(environmentOverride: {});

    FirestoreHttpClient createClient(
      Future<String> Function() computeProjectId, {
      Settings settings = settings,
    }) => FirestoreHttpClient(
      credential: Credential.fromApplicationDefaultCredentials(),
      settings: settings,
      computeProjectId: computeProjectId,
    );

    test('uses the synchronous sources without async discovery', () async {
      var calls = 0;
      final client = createClient(() async {
        calls++;
        return 'discovered';
      }, settings: settings.copyWith(projectId: 'configured'));

      expect(await client.resolveProjectId(), 'configured');
      expect(calls, 0);
    });

    test('falls back to async discovery and caches the result', () async {
      var calls = 0;
      final client = createClient(() async {
        calls++;
        return _projectId;
      });

      expect(client.getProjectId(), isNull);
      expect(await client.resolveProjectId(), _projectId);
      expect(await client.resolveProjectId(), _projectId);
      expect(client.cachedProjectId, _projectId);
      expect(calls, 1);
    });

    test('shares one discovery between concurrent callers', () async {
      var calls = 0;
      final discovery = Completer<String>();
      final client = createClient(() {
        calls++;
        return discovery.future;
      });

      final results = Future.wait([
        client.resolveProjectId(),
        client.resolveProjectId(),
      ]);
      discovery.complete(_projectId);

      expect(await results, [_projectId, _projectId]);
      expect(calls, 1);
    });

    test(
      'delivers a failed shared discovery to callers in other error zones',
      () async {
        // Created inside the lookup, so it belongs to the first caller's error
        // zone like a real discovery would.
        late Completer<String> discovery;
        final client = createClient(() {
          discovery = Completer<String>();
          return discovery.future;
        });

        Future<String> callInOwnZone() {
          final outcome = Completer<String>();
          runZonedGuarded(
            () => client.resolveProjectId().then(
              (_) => outcome.complete('ok'),
              onError: (Object e) => outcome.complete('failed: $e'),
            ),
            (e, _) => outcome.complete('uncaught: $e'),
          );
          return outcome.future;
        }

        final a = callInOwnZone();
        final b = callInOwnZone();
        discovery.completeError(StateError('metadata server down'));

        final results = await Future.wait([
          a,
          b,
        ]).timeout(const Duration(seconds: 5));
        expect(results, everyElement(startsWith('failed: Bad state')));
      },
    );

    test('retries discovery after a failure', () async {
      var calls = 0;
      final client = createClient(() async {
        calls++;
        if (calls == 1) throw StateError('metadata server unreachable');
        return _projectId;
      });

      await expectLater(client.resolveProjectId(), throwsStateError);
      expect(client.cachedProjectId, isNull);
      expect(await client.resolveProjectId(), _projectId);
      expect(calls, 2);
    });

    test('throws without discovering once the client is closed', () async {
      var calls = 0;
      final client = createClient(() async {
        calls++;
        return _projectId;
      });

      await client.close();

      await expectLater(client.resolveProjectId(), throwsStateError);
      expect(calls, 0);
    });
  });
}
