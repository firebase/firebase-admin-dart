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
  commitTime: protobuf_v1.Timestamp(seconds: 1),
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
          commit: (request) async {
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
            commit: (request) async {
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
          batchGetDocuments: (request) {
            sent = request;
            return Stream.value(
              firestore_v1.BatchGetDocumentsResponse(
                missing: '$_documents/col/doc',
                readTime: protobuf_v1.Timestamp(seconds: 1),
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

      await firestore.collection('col').get();

      expect(sent!.parent, _documents);
    });

    test(
      'AggregateQuery.get() resolves it before building the parent',
      () async {
        firestore_v1.RunAggregationQueryRequest? sent;
        stubApi<Stream<firestore_v1.RunAggregationQueryResponse>>(
          FakeFirestore(
            runAggregationQuery: (request) {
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
            partitionQuery: (request) async {
              sent = request;
              return firestore_v1.PartitionQueryResponse();
            },
          ),
        );

        await firestore.collectionGroup('col').getPartitions(2).toList();

        expect(sent!.parent, _documents);
      },
    );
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
  });
}
