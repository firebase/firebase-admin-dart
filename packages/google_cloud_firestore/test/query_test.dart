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

import 'dart:typed_data';

// `greaterThan` and `lessThan` are Pipeline expression helpers here, but this
// suite wants the `matcher` versions.
import 'package:google_cloud_firestore/google_cloud_firestore.dart'
    hide greaterThan, lessThan;
import 'package:google_cloud_firestore/src/firestore_http_client.dart';
import 'package:google_cloud_firestore_v1/firestore.dart' as firestore_v1;
import 'package:google_cloud_firestore_v1/testing.dart';
import 'package:google_cloud_protobuf/protobuf.dart' as protobuf_v1;
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'fixtures/helpers.dart';

class MockFirestoreHttpClient extends Mock implements FirestoreHttpClient {}

firestore_v1.RunQueryResponse _documentResponse({
  required String documentPath,
  required Map<String, Object?> fields,
  required Firestore firestore,
}) {
  final now = protobuf_v1.WktTimestamp(
    seconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
  );
  return firestore_v1.RunQueryResponse(
    document: firestore_v1.Document(
      name:
          'projects/$mockProjectId/databases/(default)/documents/$documentPath',
      fields: fields.map((key, value) {
        final encoded = firestore.serializer.encodeValue(value);
        return MapEntry(key, encoded!);
      }),
      createTime: now,
      updateTime: now,
    ),
    readTime: now,
  );
}

final _connectionClosedError = http.ClientException(
  'Connection closed before full header was received',
);

void main() {
  group('Query.get() retries on transient connection errors (unit)', () {
    late MockFirestoreHttpClient mockClient;
    late Firestore firestore;

    setUp(() {
      mockClient = MockFirestoreHttpClient();
      firestore = Firestore.internal(
        settings: const Settings(projectId: mockProjectId),
        client: mockClient,
      );

      when(() => mockClient.cachedProjectId).thenReturn(mockProjectId);
    });

    test('retries once and succeeds after a ClientException', () async {
      var callCount = 0;
      when(
        () => mockClient.v1<Stream<firestore_v1.RunQueryResponse>>(any()),
      ).thenAnswer((_) async {
        callCount++;
        if (callCount == 1) {
          return Stream<firestore_v1.RunQueryResponse>.error(
            _connectionClosedError,
          );
        }
        return Stream.fromIterable([
          _documentResponse(
            documentPath: 'numbers/0',
            fields: {'number': 0},
            firestore: firestore,
          ),
        ]);
      });

      final snapshot = await firestore
          .collection('numbers')
          .where('number', WhereFilter.equal, 0)
          .limit(1)
          .get();

      expect(callCount, 2);
      expect(snapshot.docs, hasLength(1));
      expect(snapshot.docs.single.get('number')?.value, 0);
    });

    test('gives up and rethrows after repeated ClientExceptions', () async {
      var callCount = 0;
      when(
        () => mockClient.v1<Stream<firestore_v1.RunQueryResponse>>(any()),
      ).thenAnswer((_) async {
        callCount++;
        return Stream<firestore_v1.RunQueryResponse>.error(
          _connectionClosedError,
        );
      });

      await expectLater(
        firestore
            .collection('numbers')
            .where('number', WhereFilter.equal, 0)
            .limit(1)
            .get(),
        throwsA(isA<http.ClientException>()),
      );

      // Retries a bounded number of times rather than forever or exactly once.
      expect(callCount, greaterThan(1));
    });
  });

  group('limitToLast() (unit)', () {
    late MockFirestoreHttpClient mockClient;
    late Firestore firestore;
    late List<firestore_v1.RunQueryRequest> requests;

    setUp(() {
      mockClient = MockFirestoreHttpClient();
      firestore = Firestore.internal(
        settings: const Settings(projectId: mockProjectId),
        client: mockClient,
      );
      requests = [];

      when(() => mockClient.cachedProjectId).thenReturn(mockProjectId);
      when(
        () => mockClient.v1<Stream<firestore_v1.RunQueryResponse>>(any()),
      ).thenAnswer((invocation) async {
        final callback =
            invocation.positionalArguments.single
                as Future<Stream<firestore_v1.RunQueryResponse>> Function(
                  firestore_v1.Firestore api,
                  String projectId,
                );
        final api = FakeFirestore(
          runQuery: (request, {retry, timeout, streamWaitTimeout}) {
            requests.add(request);
            // The backend answers the flipped (descending) query.
            return Stream.fromIterable([
              for (final n in [4, 3])
                _documentResponse(
                  documentPath: 'col/d$n',
                  fields: {'n': n},
                  firestore: firestore,
                ),
              if (request.explainOptions != null)
                firestore_v1.RunQueryResponse(
                  explainMetrics: firestore_v1.ExplainMetrics(
                    planSummary: firestore_v1.PlanSummary(),
                  ),
                ),
            ]);
          },
        );
        return callback(api, mockProjectId);
      });
    });

    test('get() reverses results back into query order', () async {
      final snapshot = await firestore
          .collection('col')
          .orderBy('n')
          .limitToLast(2)
          .get();

      expect(
        requests.single.structuredQuery!.orderBy.single.direction,
        firestore_v1.StructuredQuery_Direction.descending,
      );
      expect(snapshot.docs.map((doc) => doc.id), ['d3', 'd4']);
      expect(
        snapshot.docChanges.map((c) => (c.doc.id, c.oldIndex, c.newIndex)),
        [('d3', -1, 0), ('d4', -1, 1)],
      );
    });

    test('get() swaps and flips the cursors', () async {
      await firestore
          .collection('col')
          .orderBy('n')
          .startAfter([1])
          .endAt([9])
          .limitToLast(2)
          .get();

      final query = requests.single.structuredQuery!;
      expect(query.startAt!.before, isTrue);
      expect(query.startAt!.values.single.integerValue, 9);
      // startAfter() excludes the value, so the flipped endAt is a before bound.
      expect(query.endAt!.before, isTrue);
      expect(query.endAt!.values.single.integerValue, 1);
    });

    test('get() keeps limit() results in backend order', () async {
      final snapshot = await firestore
          .collection('col')
          .orderBy('n', descending: true)
          .limit(2)
          .get();

      expect(snapshot.docs.map((doc) => doc.id), ['d4', 'd3']);
    });

    test('aggregate queries send the flipped query', () async {
      firestore_v1.RunAggregationQueryRequest? captured;
      when(
        () => mockClient.v1<Stream<firestore_v1.RunAggregationQueryResponse>>(
          any(),
        ),
      ).thenAnswer((invocation) async {
        final callback =
            invocation.positionalArguments.single
                as Future<Stream<firestore_v1.RunAggregationQueryResponse>>
                Function(firestore_v1.Firestore api, String projectId);
        final api = FakeFirestore(
          runAggregationQuery: (request, {retry, timeout, streamWaitTimeout}) {
            captured = request;
            final alias =
                request.structuredAggregationQuery!.aggregations.single.alias;
            return Stream.value(
              firestore_v1.RunAggregationQueryResponse(
                result: firestore_v1.AggregationResult(
                  aggregateFields: {alias: firestore_v1.Value(integerValue: 7)},
                ),
              ),
            );
          },
        );
        return callback(api, mockProjectId);
      });

      final snapshot = await firestore
          .collection('col')
          .orderBy('n')
          .startAt([1])
          .endBefore([5])
          .limitToLast(2)
          .aggregate(const sum('n'))
          .get();

      final query = captured!.structuredAggregationQuery!.structuredQuery!;
      expect(
        query.orderBy.single.direction,
        firestore_v1.StructuredQuery_Direction.descending,
      );
      // Cursors are swapped and their `before` flags inverted.
      expect(query.startAt!.values.single.integerValue, 5);
      expect(query.startAt!.before, isFalse);
      expect(query.endAt!.values.single.integerValue, 1);
      expect(query.endAt!.before, isFalse);
      expect(query.limit!.value, 2);
      expect(snapshot.getSum('n'), 7);
    });

    test('vector queries send the flipped query and reverse results', () async {
      final snapshot = await firestore
          .collection('col')
          .orderBy('n')
          .limitToLast(2)
          .findNearest(
            vectorField: 'embedding',
            queryVector: [1.0, 1.0],
            limit: 2,
            distanceMeasure: DistanceMeasure.euclidean,
          )
          .get();

      final query = requests.single.structuredQuery!;
      expect(
        query.orderBy.single.direction,
        firestore_v1.StructuredQuery_Direction.descending,
      );
      expect(query.findNearest, isNotNull);
      expect(snapshot.docs.map((doc) => doc.id), ['d3', 'd4']);
    });

    test('vector explain() reverses results back into query order', () async {
      final results = await firestore
          .collection('col')
          .orderBy('n')
          .limitToLast(2)
          .findNearest(
            vectorField: 'embedding',
            queryVector: [1.0, 1.0],
            limit: 2,
            distanceMeasure: DistanceMeasure.euclidean,
          )
          .explain(const ExplainOptions(analyze: true));

      expect(results.snapshot!.docs.map((doc) => doc.id), ['d3', 'd4']);
    });

    test('aggregate and vector queries require an orderBy', () {
      final query = firestore.collection('col').limitToLast(2);
      expect(
        () => query.aggregate(const sum('n')).get(),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => query
            .findNearest(
              vectorField: 'embedding',
              queryVector: [1.0, 1.0],
              limit: 2,
              distanceMeasure: DistanceMeasure.euclidean,
            )
            .get(),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('explain() reverses results back into query order', () async {
      final results = await firestore
          .collection('col')
          .orderBy('n')
          .limitToLast(2)
          .explain(const ExplainOptions(analyze: true));

      expect(results.snapshot!.docs.map((doc) => doc.id), ['d3', 'd4']);
    });
  });

  group('field paths in the request (unit)', () {
    test('quotes and escapes segments that are not identifiers', () async {
      final mockClient = MockFirestoreHttpClient();
      final firestore = Firestore.internal(
        settings: const Settings(projectId: mockProjectId),
        client: mockClient,
      );
      when(() => mockClient.cachedProjectId).thenReturn(mockProjectId);

      firestore_v1.RunQueryRequest? captured;
      when(
        () => mockClient.v1<Stream<firestore_v1.RunQueryResponse>>(any()),
      ).thenAnswer((invocation) async {
        final callback =
            invocation.positionalArguments.single
                as Future<Stream<firestore_v1.RunQueryResponse>> Function(
                  firestore_v1.Firestore api,
                  String projectId,
                );
        final api = FakeFirestore(
          runQuery: (request, {retry, timeout, streamWaitTimeout}) {
            captured = request;
            return const Stream.empty();
          },
        );
        return callback(api, mockProjectId);
      });

      await firestore
          .collection('books')
          .where('a`b', WhereFilter.equal, 1)
          .orderBy(FieldPath(const ['c.d', r'e\f']))
          .get();

      final query = captured!.structuredQuery!;
      // Matches the Node SDK's FieldPath.formattedName: a backtick inside a
      // segment is escaped, not replaced.
      expect(query.where!.fieldFilter!.field!.fieldPath, r'`a\`b`');
      expect(query.orderBy.first.field!.fieldPath, r'`c.d`.`e\\f`');
    });
  });

  group('DocumentSnapshot cursors (unit)', () {
    late MockFirestoreHttpClient mockClient;
    late Firestore firestore;
    late List<firestore_v1.RunQueryRequest> requests;

    setUp(() {
      mockClient = MockFirestoreHttpClient();
      firestore = Firestore.internal(
        settings: const Settings(projectId: mockProjectId),
        client: mockClient,
      );
      requests = [];

      when(() => mockClient.cachedProjectId).thenReturn(mockProjectId);
      when(
        () => mockClient.v1<Stream<firestore_v1.RunQueryResponse>>(any()),
      ).thenAnswer((invocation) async {
        final callback =
            invocation.positionalArguments.single
                as Future<Stream<firestore_v1.RunQueryResponse>> Function(
                  firestore_v1.Firestore api,
                  String projectId,
                );
        final api = FakeFirestore(
          runQuery: (request, {retry, timeout, streamWaitTimeout}) {
            requests.add(request);
            return Stream.value(
              _documentResponse(
                documentPath: 'books/book1',
                fields: {'genre': 'Fantasy', 'rating': 5, 'title': 'Dune'},
                firestore: firestore,
              ),
            );
          },
        );
        return callback(api, mockProjectId);
      });
    });

    /// Runs `query.startAfterDocument(...)` and returns the orderings and the
    /// cursor values it sends.
    Future<(List<String>, List<firestore_v1.Value>)> startAfterDocument(
      Query<DocumentData> query,
    ) async {
      final snapshot = (await query.get()).docs.single;
      await query.startAfterDocument(snapshot).get();

      final structuredQuery = requests.last.structuredQuery!;
      final orderings = [
        for (final order in structuredQuery.orderBy)
          '${order.field!.fieldPath} ${order.direction.value}',
      ];
      expect(structuredQuery.startAt!.before, isFalse);
      return (orderings, structuredQuery.startAt!.values);
    }

    test('orders by a != field before the document key', () async {
      // Regression: '!=' was not an inequality, so the cursor ordered by the
      // document key alone instead of the order the backend uses.
      final (orderings, values) = await startAfterDocument(
        firestore
            .collection('books')
            .where('genre', WhereFilter.notEqual, 'Horror'),
      );

      expect(orderings, ['genre ASCENDING', '__name__ ASCENDING']);
      expect(values.first.stringValue, 'Fantasy');
      expect(values.last.referenceValue, endsWith('/documents/books/book1'));
    });

    test('orders by every inequality field, in field path order', () async {
      final (orderings, values) = await startAfterDocument(
        firestore
            .collection('books')
            .where('rating', WhereFilter.greaterThan, 4)
            .where('genre', WhereFilter.notIn, ['Horror']),
      );

      expect(orderings, [
        'genre ASCENDING',
        'rating ASCENDING',
        '__name__ ASCENDING',
      ]);
      expect(values.map((value) => value.stringValue ?? value.integerValue), [
        'Fantasy',
        5,
        null,
      ]);
    });

    test('appends inequality fields after the explicit orderBy', () async {
      final (orderings, _) = await startAfterDocument(
        firestore
            .collection('books')
            .where('rating', WhereFilter.greaterThan, 4)
            .orderBy('title', descending: true),
      );

      expect(orderings, [
        'title DESCENDING',
        'rating DESCENDING',
        '__name__ DESCENDING',
      ]);
    });
  });

  group('cursor equality (unit)', () {
    late Firestore firestore;

    setUp(() {
      firestore = Firestore.internal(
        settings: const Settings(projectId: mockProjectId),
        client: MockFirestoreHttpClient(),
      );
    });

    Query<DocumentData> startAt(List<Object?> values) =>
        firestore.collection('col').orderBy('a').startAt(values);

    test('compares values by their encoded form', () {
      expect(startAt([1]), startAt([1]));
      expect(startAt([1]).hashCode, startAt([1]).hashCode);
      expect(startAt([1]), isNot(startAt([1.0])));
      expect(startAt([1]), isNot(startAt([2])));
      expect(
        startAt([
          {
            'ref': firestore.doc('col/a'),
            'list': [1, 'x'],
          },
        ]),
        startAt([
          {
            'ref': firestore.doc('col/a'),
            'list': [1, 'x'],
          },
        ]),
      );
      expect(
        startAt([
          {'ref': firestore.doc('col/a')},
        ]),
        isNot(
          startAt([
            {'ref': firestore.doc('col/b')},
          ]),
        ),
      );
      expect(
        firestore.collection('col').orderBy('a').startAt([1]),
        isNot(firestore.collection('col').orderBy('a').startAfter([1])),
      );
    });

    test('keeps the values as they were when the cursor was set', () {
      final list = [1, 2];
      final map = <String, Object?>{'a': 1};
      final query = startAt([
        {'list': list, 'map': map},
      ]);

      list.add(3);
      map['a'] = Object();

      expect(
        query,
        startAt([
          {
            'list': [1, 2],
            'map': {'a': 1},
          },
        ]),
      );
    });

    test('compares bytes by content', () {
      final bytes = Uint8List.fromList([1, 2]);
      expect(startAt([bytes]), startAt([bytes]));
      expect(
        startAt([bytes]),
        startAt([
          Uint8List.fromList([1, 2]),
        ]),
      );
      expect(
        startAt([bytes]),
        isNot(
          startAt([
            Uint8List.fromList([1, 3]),
          ]),
        ),
      );
    });

    test('hashes equal cursors alike and spreads different ones', () {
      expect(
        startAt([firestore.doc('col/a')]).hashCode,
        startAt([firestore.doc('col/a')]).hashCode,
      );
      expect(startAt(['x']).hashCode, isNot(startAt(['y']).hashCode));
    });

    test('rejects cyclic values and non-String map keys eagerly', () {
      final cyclic = <Object?>[];
      cyclic.add(cyclic);
      expect(() => startAt([cyclic]), throwsA(isA<ArgumentError>()));
      expect(
        () => startAt([
          {1: 'x'},
        ]),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('ignores the converter of a reference', () {
      final ref = firestore.doc('col/a');
      expect(
        startAt([ref]),
        startAt([
          ref.withConverter<Object?>(
            fromFirestore: (snapshot) => snapshot.data(),
            toFirestore: (value) => {},
          ),
        ]),
      );
    });
  });

  group('query interface', () {
    late Firestore firestore;

    setUp(() async => firestore = await createFirestore());

    test('overrides ==', () {
      final queryA = firestore.collection('col1');
      final queryB = firestore.collection('col1');

      void queryEquals(
        List<Query<Object?>> equals, [
        List<Query<Object?>> notEquals = const [],
      ]) {
        for (var i = 0; i < equals.length; ++i) {
          for (final equal in equals) {
            expect(equals[i], equal);
            expect(equal, equals[i]);
          }

          for (final notEqual in notEquals) {
            expect(equals[i], isNot(notEqual));
            expect(notEqual, isNot(equals[i]));
          }
        }
      }

      queryEquals([
        queryA.where('a', WhereFilter.equal, '1'),
        queryB.where('a', WhereFilter.equal, '1'),
      ]);

      queryEquals([
        queryA
            .where('a', WhereFilter.equal, '1')
            .where('b', WhereFilter.equal, 2),
        queryB
            .where('a', WhereFilter.equal, '1')
            .where('b', WhereFilter.equal, 2),
      ]);

      queryEquals(
        [
          queryA.orderBy('__name__'),
          queryA.orderBy('__name__', descending: false),
          queryB.orderBy(FieldPath.documentId),
        ],
        [
          queryA.orderBy('foo'),
          queryB.orderBy(FieldPath.documentId, descending: true),
        ],
      );

      queryEquals(
        [
          queryA.orderBy('foo').startAt([
            {'b': 1},
          ]),
          queryB.orderBy('foo').startAt([
            {'b': 1},
          ]),
        ],
        [
          queryA.orderBy('foo').startAt([
            {'b': 2},
          ]),
        ],
      );

      queryEquals(
        [queryA.limit(0), queryB.limit(0).limit(0)],
        [queryA, queryB.limit(10)],
      );

      queryEquals(
        [queryA.offset(0), queryB.offset(0).offset(0)],
        [queryA, queryB.offset(10)],
      );

      queryEquals(
        [
          queryA.orderBy('foo').startAt(['a']),
          queryB.orderBy('foo').startAt(['a']),
        ],
        [
          queryA.orderBy('foo').startAfter(['a']),
          queryB.orderBy('foo').endAt(['a']),
          queryA.orderBy('foo').endBefore(['a']),
          queryB.orderBy('foo').startAt(['b']),
          queryA.orderBy('bar').startAt(['a']),
        ],
      );

      queryEquals(
        [
          queryA.orderBy('foo').startAfter(['a']),
          queryB.orderBy('foo').startAfter(['a']),
        ],
        [
          queryA.orderBy('foo').startAfter(['b']),
          queryB.orderBy('bar').startAfter(['a']),
        ],
      );

      queryEquals(
        [
          queryA.orderBy('foo').endBefore(['a']),
          queryB.orderBy('foo').endBefore(['a']),
        ],
        [
          queryA.orderBy('foo').endBefore(['b']),
          queryB.orderBy('bar').endBefore(['a']),
        ],
      );

      queryEquals(
        [
          queryA.orderBy('foo').endAt(['a']),
          queryB.orderBy('foo').endAt(['a']),
        ],
        [
          queryA.orderBy('foo').endAt(['b']),
          queryB.orderBy('bar').endAt(['a']),
        ],
      );

      queryEquals([
        queryA.orderBy('foo').orderBy('__name__').startAt([
          'b',
          queryA.doc('c'),
        ]),
        queryB.orderBy('foo').orderBy('__name__').startAt([
          'b',
          queryA.doc('c'),
        ]),
      ]);
    });

    test('accepts all variations', () async {
      final query = firestore
          .collection('allVarations')
          .where('foo', WhereFilter.equal, '1')
          .orderBy('foo')
          .limit(10);

      final snapshot = await query.get();

      expect(snapshot.docs, isEmpty);
      expect(snapshot.query, query);
    });

    test('Supports empty gets', () async {
      final snapshot = await firestore.collection('emptyget').get();

      expect(snapshot.docs, isEmpty);
      expect(snapshot.readTime, isNotNull);
    });

    // TODO handle retries

    test('propagates withConverter() through QueryOptions', () async {
      final collection = firestore
          .collection('withConverterQueryOptions')
          .withConverter<int>(
            fromFirestore: (snapshot) => snapshot.data()['value']! as int,
            toFirestore: (value) => {'value': value},
          );

      await collection.doc('doc').set(42);
      await collection.doc('doc2').set(1);

      final query = collection.where('value', WhereFilter.equal, 1);
      expect(query, isA<Query<int>>());

      final snapshot = await query.get();

      expect(snapshot.docs.single.ref, collection.doc('doc2'));
      expect(snapshot.docs.single.data(), 1);
    });

    test('supports OR queries with cursors', () async {
      final collection = firestore.collection('orQueryWithCursors');
      final query = collection
          .orderBy('a')
          .whereFilter(
            Filter.or([
              Filter.where('a', WhereFilter.greaterThanOrEqual, 4),
              Filter.where('a', WhereFilter.equal, 2),
              // Unused due to startAt
              Filter.where('a', WhereFilter.equal, 0),
            ]),
          )
          .startAt([1])
          .limit(3);

      await Future.wait([
        collection.doc('0').set({'a': 0}),
        collection.doc('1').set({'a': 1}),
        collection.doc('2').set({'a': 2}),
        collection.doc('3').set({'a': 3}),
        collection.doc('4').set({'a': 4}),
        collection.doc('5').set({'a': 5}),
        collection.doc('6').set({'a': 6}),
      ]);

      final snapshot = await query.get();

      expect(snapshot.docs.map((doc) => doc.id), ['2', '4', '5']);
    });
  }, tags: 'firebase-emulator');

  group('where()', () {
    late Firestore firestore;

    setUp(() async => firestore = await createFirestore());

    test('handles all operators', () {
      expect(
        WhereFilter.equal.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.equal,
      );
      expect(
        WhereFilter.greaterThan.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.greaterThan,
      );
      expect(
        WhereFilter.greaterThanOrEqual.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.greaterThanOrEqual,
      );
      expect(
        WhereFilter.lessThan.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.lessThan,
      );
      expect(
        WhereFilter.lessThanOrEqual.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.lessThanOrEqual,
      );
      expect(
        WhereFilter.notEqual.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.notEqual,
      );
      expect(
        WhereFilter.isIn.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.in$,
      );
      expect(
        WhereFilter.notIn.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.notIn,
      );
      expect(
        WhereFilter.arrayContains.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.arrayContains,
      );
      expect(
        WhereFilter.arrayContainsAny.proto,
        firestore_v1.StructuredQuery_FieldFilter_Operator.arrayContainsAny,
      );
    });

    test('accepts objects', () async {
      final collection = firestore.collection('whereObjects');
      final doc = collection.doc('doc');

      await doc.set({
        'a': {'b': 1},
      });

      final snapshot = await collection.where('a', WhereFilter.equal, {
        'b': 1,
      }).get();

      expect(snapshot.docs.single.ref, doc);
    });

    test('supports field path objects', () async {
      final collection = firestore.collection('whereFieldPathObj');
      final doc = collection.doc('doc');

      await doc.set({
        'a': {'b': 1},
      });

      final snapshot = await collection
          .where(FieldPath(const ['a', 'b']), WhereFilter.equal, 1)
          .get();

      expect(snapshot.docs.single.ref, doc);
    });

    test('supports reference array for IN queries', () async {
      final collection = firestore.collection('whereReferenceArray');

      final doc2 = collection.doc('doc');
      await doc2.set({});
      await collection.doc('doc2').set({});

      final snapshot = await collection.where(
        FieldPath.documentId,
        WhereFilter.isIn,
        [doc2],
      ).get();

      expect(snapshot.docs.single.ref, doc2);
    });

    test('Fields of IN queries are not used in implicit order by', () async {
      final collection = firestore.collection('whereInImplicitOrderBy');

      await collection.doc('b').set({'foo': 'bar'});
      await collection.doc('a').set({'foo': 'bar'});

      final snapshot = await collection.where('foo', WhereFilter.isIn, [
        'bar',
      ]).get();

      expect(snapshot.docs.map((doc) => doc.id), ['a', 'b']);
    });

    test('throws if in/not-in have non-reference values', () {
      final collection = firestore.collection('whereInValidation');

      expect(
        () => collection.where(FieldPath.documentId, WhereFilter.isIn, [1]),
        throwsA(isA<ArgumentError>()),
      );

      expect(
        () => collection.where(FieldPath.documentId, WhereFilter.notIn, [1]),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'throws if FieldPath.documentId is used with array-contains/array-contains-any',
      () {
        final collection = firestore.collection('whereArrayContainsValidation');

        expect(
          () => collection.where(
            FieldPath.documentId,
            WhereFilter.arrayContains,
            [collection.doc('doc')],
          ),
          throwsA(isA<ArgumentError>()),
        );

        expect(
          () => collection.where(
            FieldPath.documentId,
            WhereFilter.arrayContainsAny,
            [collection.doc('doc')],
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    test('rejects field paths as value', () {
      final collection = firestore.collection('whereFieldPathValue');

      expect(
        () => collection.where('foo', WhereFilter.equal, FieldPath.documentId),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects field delete as value', () {
      final collection = firestore.collection('whereFieldDeleteValue');

      expect(
        () => collection.where('foo', WhereFilter.equal, FieldValue.delete),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects custom classes as value', () {
      final collection = firestore.collection('whereObject');

      expect(
        () => collection.where('foo', WhereFilter.equal, Object()),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('supports isNull', () async {
      final collection = firestore.collection('whereNull');

      final doc = collection.doc('doc');
      await doc.set({'a': null});
      await collection.doc('doc2').set({'a': 42});

      final snapshot = await collection
          .where('a', WhereFilter.equal, null)
          .get();

      expect(snapshot.docs.single.ref, doc);
    });

    test('supports isNotNull', () async {
      final collection = firestore.collection('whereNull');

      final doc = collection.doc('doc');
      await doc.set({'a': 42});
      await collection.doc('doc2').set({'a': null});

      final snapshot = await collection
          .where('a', WhereFilter.notEqual, null)
          .get();

      expect(snapshot.docs.single.ref, doc);
    });

    test('rejects invalid null/nan filters', () {
      final collection = firestore.collection('whereNull');

      expect(
        () => collection.where('foo', WhereFilter.greaterThan, null),
        throwsA(isA<ArgumentError>()),
      );

      expect(
        () => collection.where('foo', WhereFilter.greaterThan, double.nan),
        throwsA(isA<ArgumentError>()),
      );
    });
  }, tags: 'firebase-emulator');

  group('orderBy', () {
    late Firestore firestore;

    setUp(() async => firestore = await createFirestore());

    test('accepts asc', () async {
      final collection = firestore.collection('orderByAsc');

      await collection.doc('a').set({'foo': 1});
      await collection.doc('b').set({'foo': 2});

      final snapshot = await collection.orderBy('foo').get();
      expect(snapshot.docs.map((doc) => doc.id), ['a', 'b']);

      final snapshot2 = await collection.orderBy('foo', descending: true).get();
      expect(snapshot2.docs.map((doc) => doc.id), ['b', 'a']);
    });

    test('rejecs call after cursor', () {
      final collection = firestore.collection('orderByAfterCursor');

      expect(
        () => collection.orderBy('foo').startAt(['foo']).orderBy('bar'),
        throwsA(isA<ArgumentError>()),
      );

      expect(
        () => collection
            .where('foo', WhereFilter.equal, 0)
            .startAt(['foo'])
            .where('bar', WhereFilter.equal, 0),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('concatenantes orders', () async {
      final collection = firestore.collection('orderByConcat');

      await collection.doc('d').set({'foo': 1, 'bar': 1});
      await collection.doc('c').set({'foo': 1, 'bar': 2});
      await collection.doc('b').set({'foo': 2, 'bar': 1});
      await collection.doc('a').set({'foo': 2, 'bar': 2});

      final snapshot = await collection.orderBy('foo').orderBy('bar').get();
      expect(snapshot.docs.map((doc) => doc.id), ['d', 'c', 'b', 'a']);
    });
  }, tags: 'firebase-emulator');

  group('limit()', () {
    late Firestore firestore;

    setUp(() async => firestore = await createFirestore());

    test('uses latest limit', () async {
      final collection = firestore.collection('limitLatest');

      await collection.doc('a').set({'foo': 1});
      await collection.doc('b').set({'foo': 2});
      await collection.doc('c').set({'foo': 3});

      final snapshot = await collection.limit(1).limit(2).get();
      expect(snapshot.docs.map((doc) => doc.id), ['a', 'b']);
    });
  }, tags: 'firebase-emulator');

  group('limitToLatest()', () {
    late Firestore firestore;

    setUp(() async => firestore = await createFirestore());

    test('uses latest limit', () async {
      final collection = firestore.collection('limitLatest');

      await collection.doc('a').set({'foo': 1});
      await collection.doc('b').set({'foo': 2});
      await collection.doc('c').set({'foo': 3});

      final snapshot = await collection
          .orderBy('foo')
          .limitToLast(1)
          .limitToLast(2)
          .get();
      expect(snapshot.docs.map((doc) => doc.id), ['b', 'c']);
    });

    test('returns results and docChanges in query order', () async {
      final collection = firestore.collection('limitToLastOrder');

      await collection.doc('d1').set({'n': 1});
      await collection.doc('d2').set({'n': 2});
      await collection.doc('d3').set({'n': 3});
      await collection.doc('d4').set({'n': 4});

      final ascending = await collection.orderBy('n').limitToLast(2).get();
      expect(ascending.docs.map((doc) => doc.id), ['d3', 'd4']);
      expect(ascending.docChanges.map((c) => (c.doc.id, c.newIndex)), [
        ('d3', 0),
        ('d4', 1),
      ]);

      final descending = await collection
          .orderBy('n', descending: true)
          .limitToLast(2)
          .get();
      expect(descending.docs.map((doc) => doc.id), ['d2', 'd1']);
    });

    test('aggregates over the last documents', () async {
      final collection = firestore.collection('limitToLastAggregate');

      for (var n = 1; n <= 4; n++) {
        await collection.doc('d$n').set({'n': n});
      }

      final snapshot = await collection
          .orderBy('n')
          .limitToLast(2)
          .aggregate(const sum('n'), const average('n'))
          .get();
      expect(snapshot.getSum('n'), 7);
      expect(snapshot.getAverage('n'), 3.5);
    });

    test('returns results in query order inside a transaction', () async {
      final collection = firestore.collection('limitToLastTxn');

      await collection.doc('d1').set({'n': 1});
      await collection.doc('d2').set({'n': 2});
      await collection.doc('d3').set({'n': 3});

      final ids = await firestore.runTransaction((txn) async {
        final snapshot = await txn.getQuery(
          collection.orderBy('n').limitToLast(2),
        );
        return snapshot.docs.map((doc) => doc.id).toList();
      });
      expect(ids, ['d2', 'd3']);
    });
  }, tags: 'firebase-emulator');
}
