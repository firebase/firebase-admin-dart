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
import 'package:google_cloud_firestore/src/firestore.dart'
    show maxBatchPayloadBytes;
import 'package:google_cloud_firestore/src/firestore_http_client.dart';
import 'package:google_cloud_firestore_v1/firestore.dart' as firestore_v1;
import 'package:google_cloud_firestore_v1/testing.dart';
import 'package:google_cloud_protobuf/protobuf.dart' as protobuf_v1;
import 'package:google_cloud_rpc/rpc.dart' as rpc;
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

    test(
      'BulkWriter enqueues DocumentReference fields before discovery without leaking placeholder projectId',
      () async {
        final discovery = Completer<String>();
        when(
          () => client.resolveProjectId(),
        ).thenAnswer((_) => discovery.future.then((id) => resolved = id));

        firestore_v1.BatchWriteRequest? sent;
        stubApi<firestore_v1.BatchWriteResponse>(
          FakeFirestore(
            batchWrite: (request, {retry, timeout}) async {
              sent = request;
              return firestore_v1.BatchWriteResponse(
                writeResults: [
                  for (var i = 0; i < request.writes.length; i++)
                    firestore_v1.WriteResult(
                      updateTime: protobuf_v1.WktTimestamp(seconds: 1),
                    ),
                ],
                status: [
                  for (var i = 0; i < request.writes.length; i++)
                    rpc.Status(code: 0),
                ],
              );
            },
          ),
        );

        final otherFirestore = Firestore(
          settings: const Settings(projectId: 'other-known-project'),
        );
        final writer = firestore.bulkWriter(
          const BulkWriterOptions(throttling: DisabledThrottling()),
        );
        final w1 = writer.set(firestore.doc('col/a'), {
          'target': firestore.doc('col/b'),
          'otherRef': otherFirestore.doc('col/ext'),
          'nested': {
            'arr': [firestore.doc('col/arr-ref')],
          },
          'literal':
              'projects/${'x' * 64}/databases/(default)/documents/untouched',
          'unionRefs': FieldValue.arrayUnion([firestore.doc('col/u-ref')]),
          'removeRefs': FieldValue.arrayRemove([firestore.doc('col/r-ref')]),
          'count': const FieldValue.increment(3),
          'updatedAt': FieldValue.serverTimestamp,
        });
        final w2 = writer.update(firestore.doc('col/c'), {
          FieldPath(const ['link']): firestore.doc('col/d'),
        });
        final w3 = writer.delete(firestore.doc('col/del'));

        // Placeholder project ID used during sizing must never leak.
        expect(() => firestore.projectId, throwsStateError);
        expect(firestore.toJSON()['projectId'], isNull);

        final closeFuture = writer.close();
        discovery.complete(_projectId);
        await closeFuture;
        await Future.wait([w1, w2, w3]);

        expect(sent!.database, _database);
        expect(sent!.writes, hasLength(3));
        final docA = sent!.writes[0].update!;
        expect(docA.name, '$_documents/col/a');
        expect(docA.fields['target']!.referenceValue, '$_documents/col/b');
        expect(
          docA.fields['otherRef']!.referenceValue,
          'projects/other-known-project/databases/(default)/documents/col/ext',
        );
        expect(
          docA
              .fields['nested']!
              .mapValue!
              .fields['arr']!
              .arrayValue!
              .values
              .single
              .referenceValue,
          '$_documents/col/arr-ref',
        );
        // Literal string values must never be rewritten during rebinding.
        expect(
          docA.fields['literal']!.stringValue,
          'projects/${'x' * 64}/databases/(default)/documents/untouched',
        );
        expect(
          sent!
              .writes[0]
              .updateTransforms[0]
              .appendMissingElements!
              .values
              .single
              .referenceValue,
          '$_documents/col/u-ref',
        );
        expect(
          sent!
              .writes[0]
              .updateTransforms[1]
              .removeAllFromArray!
              .values
              .single
              .referenceValue,
          '$_documents/col/r-ref',
        );
        expect(sent!.writes[0].updateTransforms[2].increment!.integerValue, 3);
        expect(
          sent!.writes[0].updateTransforms[3].setToServerValue,
          firestore_v1.DocumentTransform_FieldTransform_ServerValue.requestTime,
        );
        expect(sent!.writes[1].update!.name, '$_documents/col/c');
        expect(
          sent!.writes[1].update!.fields['link']!.referenceValue,
          '$_documents/col/d',
        );
        expect(sent!.writes[2].delete, '$_documents/col/del');
      },
    );

    test(
      'BulkWriter retry reuses materialized write after lazy projectId discovery',
      () async {
        final sentRequests = <firestore_v1.BatchWriteRequest>[];
        var attempts = 0;
        stubApi<firestore_v1.BatchWriteResponse>(
          FakeFirestore(
            batchWrite: (request, {retry, timeout}) async {
              sentRequests.add(request);
              attempts++;
              if (attempts == 1) {
                return firestore_v1.BatchWriteResponse(
                  writeResults: [firestore_v1.WriteResult()],
                  status: [rpc.Status(code: StatusCode.aborted.value)],
                );
              }
              return firestore_v1.BatchWriteResponse(
                writeResults: [
                  firestore_v1.WriteResult(
                    updateTime: protobuf_v1.WktTimestamp(seconds: 1),
                  ),
                ],
                status: [rpc.Status(code: 0)],
              );
            },
          ),
        );

        var toFirestoreCalls = 0;
        final ref = firestore
            .doc('col/lazy-retry')
            .withConverter<String>(
              fromFirestore: (_) => '',
              toFirestore: (value) {
                toFirestoreCalls++;
                return <String, Object?>{
                  'val': value,
                  'ref': firestore.doc('col/target'),
                };
              },
            );

        final writer = firestore.bulkWriter(
          const BulkWriterOptions(throttling: DisabledThrottling()),
        )..setDelayFn((_) async {});
        final writeFuture = writer.set(ref, 'hello');
        await writer.close();
        await writeFuture;

        expect(toFirestoreCalls, 1);
        expect(sentRequests, hasLength(2));
        expect(
          identical(
            sentRequests[0].writes.single,
            sentRequests[1].writes.single,
          ),
          isTrue,
        );
        expect(
          sentRequests[1].writes.single.update!.fields['ref']!.referenceValue,
          '$_documents/col/target',
        );
      },
    );

    test(
      'BulkWriter enforces 10 MiB REST/JSON byte budget before projectId resolves',
      () async {
        final discovery = Completer<String>();
        when(
          () => client.resolveProjectId(),
        ).thenAnswer((_) => discovery.future.then((id) => resolved = id));

        final sentRequests = <firestore_v1.BatchWriteRequest>[];
        stubApi<firestore_v1.BatchWriteResponse>(
          FakeFirestore(
            batchWrite: (request, {retry, timeout}) async {
              sentRequests.add(request);
              return firestore_v1.BatchWriteResponse(
                writeResults: [
                  for (var i = 0; i < request.writes.length; i++)
                    firestore_v1.WriteResult(
                      updateTime: protobuf_v1.WktTimestamp(seconds: 1),
                    ),
                ],
                status: [
                  for (var i = 0; i < request.writes.length; i++)
                    rpc.Status(code: 0),
                ],
              );
            },
          ),
        );

        final writer = firestore.bulkWriter(
          const BulkWriterOptions(throttling: DisabledThrottling()),
        );
        final sixMiB = Uint8List(6 * 1024 * 1024);
        final w1 = writer.set(firestore.doc('col/big-1'), {'blob': sixMiB});
        final w2 = writer.set(firestore.doc('col/big-2'), {'blob': sixMiB});

        expect(() => firestore.projectId, throwsStateError);

        final closeFuture = writer.close();
        discovery.complete(_projectId);
        await closeFuture;
        await Future.wait([w1, w2]);

        expect(sentRequests.map((r) => r.writes.length).toList(), [1, 1]);
        for (final req in sentRequests) {
          expect(req.database, _database);
          expect(
            utf8.encode(jsonEncode(req.toJson())).length,
            lessThanOrEqualTo(maxBatchPayloadBytes),
          );
        }
      },
    );

    test(
      'BulkWriter snapshots mutable Map/List eagerly before projectId discovery so mutations cannot corrupt payloads or bypass 10 MiB budget',
      () async {
        final discovery = Completer<String>();
        when(
          () => client.resolveProjectId(),
        ).thenAnswer((_) => discovery.future.then((id) => resolved = id));

        final sentRequests = <firestore_v1.BatchWriteRequest>[];
        stubApi<firestore_v1.BatchWriteResponse>(
          FakeFirestore(
            batchWrite: (request, {retry, timeout}) async {
              sentRequests.add(request);
              return firestore_v1.BatchWriteResponse(
                writeResults: [
                  for (var i = 0; i < request.writes.length; i++)
                    firestore_v1.WriteResult(
                      updateTime: protobuf_v1.WktTimestamp(seconds: 1),
                    ),
                ],
                status: [
                  for (var i = 0; i < request.writes.length; i++)
                    rpc.Status(code: 0),
                ],
              );
            },
          ),
        );

        final writer = firestore.bulkWriter(
          const BulkWriterOptions(throttling: DisabledThrottling()),
        );
        final items = <Object?>['initial'];
        final row = <String, Object?>{
          'text': 'small',
          'items': items,
          'ref': firestore.doc('col/target'),
        };

        final w1 = writer.set(firestore.doc('col/doc-1'), row);
        // Mutate the reused Map and List aggressively (growing past 8 MiB)
        // immediately after enqueueing doc-1, before discovery completes.
        row['text'] = 'mutated';
        items.add('x' * (8 * 1024 * 1024));
        row['huge'] = 'y' * (8 * 1024 * 1024);

        final w2 = writer.set(firestore.doc('col/doc-2'), {'ok': true});

        final closeFuture = writer.close();
        discovery.complete(_projectId);
        await closeFuture;
        await Future.wait([w1, w2]);

        expect(sentRequests, hasLength(1));
        expect(sentRequests.single.writes, hasLength(2));
        expect(
          utf8.encode(jsonEncode(sentRequests.single.toJson())).length,
          lessThanOrEqualTo(maxBatchPayloadBytes),
        );

        final doc1Fields = sentRequests.single.writes[0].update!.fields;
        expect(doc1Fields['text']!.stringValue, 'small');
        expect(
          doc1Fields['items']!.arrayValue!.values.map((v) => v.stringValue),
          ['initial'],
        );
        expect(doc1Fields['ref']!.referenceValue, '$_documents/col/target');
        expect(doc1Fields.containsKey('huge'), isFalse);
      },
    );

    test(
      'BulkWriter restores placeholder projectId when synchronous serialization throws before discovery',
      () {
        final writer = firestore.bulkWriter(
          const BulkWriterOptions(throttling: DisabledThrottling()),
        );

        // Non-String map keys pass _validateUserInput and fail inside
        // _materializeWrite (within _withPlaceholderProjectId).
        expect(
          () => writer.set(firestore.doc('col/bad-key'), {
            'm': <Object, Object>{1: 'a'},
          }),
          throwsA(isA<TypeError>()),
        );

        // _withPlaceholderProjectId's finally block must restore null.
        expect(() => firestore.projectId, throwsStateError);
        expect(firestore.toJSON()['projectId'], isNull);
        expect(writer.pendingOperationsCount, 0);
      },
    );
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
