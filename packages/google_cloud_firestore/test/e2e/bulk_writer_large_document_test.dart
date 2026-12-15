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

/// Live E2E coverage of `BulkWriter` 10 MiB REST/JSON payload byte-budget
/// splitting, solo large-document writes, and live forced retries on Standard
/// and Enterprise Firestore databases.
@Tags(['prod'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:google_cloud_firestore/google_cloud_firestore.dart';
import 'package:test/test.dart';

/// Environment variable naming the GCP project for live large-document E2E runs.
const _projectIdEnv = 'FIRESTORE_LARGE_DOC_E2E_PROJECT_ID';

/// Environment variable naming the Firestore database ID to target.
const _databaseIdEnv = 'FIRESTORE_LARGE_DOC_E2E_DATABASE_ID';

/// Optional environment variable overriding the Firestore API host.
const _hostEnv = 'FIRESTORE_LARGE_DOC_E2E_HOST';

/// Optional override controlling whether Enterprise >1 MiB document tests run.
///
/// Accepts `yes`/`true`/`1` or `no`/`false`/`0`. When unset, defaults to
/// running >1 MiB document tests whenever [_databaseIdEnv] is not `(default)`.
const _runLargeDocTestsEnv = 'FIRESTORE_RUN_LARGE_DOC_TESTS';

const _skipReason =
    'Set both FIRESTORE_LARGE_DOC_E2E_PROJECT_ID and '
    'FIRESTORE_LARGE_DOC_E2E_DATABASE_ID to run live BulkWriter large-document '
    'E2E tests against Firestore.';

const _enterpriseSkipReason =
    'Set FIRESTORE_RUN_LARGE_DOC_TESTS=yes (or target a non-(default) '
    'Enterprise database) to run >1 MiB document tests.';

const _kib = 1024;
const _mib = 1024 * 1024;

/// 15.9 MiB UTF-8 byte target (~105 KiB under Enterprise's 16 MiB doc limit
/// and well above the 10 MiB batch byte budget so every write ships solo).
const _enterpriseLargeDocUtf8Bytes = 159 * _mib ~/ 10;

const _sixMib = 6 * _mib;
const _sixHundredKib = 600 * _kib;
const _nineHundredKib = 900 * _kib;

final class _E2ETarget {
  const _E2ETarget({
    required this.projectId,
    required this.databaseId,
    required this.host,
    required this.runEnterpriseLargeDocTests,
  });

  factory _E2ETarget.fromEnvironment() {
    final projectId = Platform.environment[_projectIdEnv];
    final databaseId = Platform.environment[_databaseIdEnv];
    final rawHost = Platform.environment[_hostEnv]?.trim();
    final host = (rawHost != null && rawHost.isNotEmpty) ? rawHost : null;
    final rawOverride = Platform.environment[_runLargeDocTestsEnv]
        ?.trim()
        .toLowerCase();

    final bool runEnterprise;
    if (rawOverride == 'yes' || rawOverride == 'true' || rawOverride == '1') {
      runEnterprise = true;
    } else if (rawOverride == 'no' ||
        rawOverride == 'false' ||
        rawOverride == '0') {
      runEnterprise = false;
    } else {
      runEnterprise =
          databaseId != null &&
          databaseId.isNotEmpty &&
          databaseId != '(default)';
    }

    return _E2ETarget(
      projectId: projectId,
      databaseId: databaseId,
      host: host,
      runEnterpriseLargeDocTests: runEnterprise,
    );
  }

  final String? projectId;
  final String? databaseId;
  final String? host;
  final bool runEnterpriseLargeDocTests;

  bool get enabled =>
      projectId != null &&
      projectId!.isNotEmpty &&
      databaseId != null &&
      databaseId!.isNotEmpty;
}

String _makeTaggedAsciiPayload(int byteLength, String prefix, String suffix) {
  final fillerLength = byteLength - prefix.length - suffix.length;
  if (fillerLength < 0) {
    throw ArgumentError('byteLength $byteLength too small for tags');
  }
  return '$prefix${'a' * fillerLength}$suffix';
}

String _makeTaggedRepeatedUnitPayload({
  required int targetUtf8Bytes,
  required String unit,
  required int unitUtf8Bytes,
  required String prefix,
  required String suffix,
}) {
  final remainingBytes = targetUtf8Bytes - prefix.length - suffix.length;
  final repeatCount = remainingBytes ~/ unitUtf8Bytes;
  return '$prefix${unit * repeatCount}$suffix';
}

Uint8List _makeBinaryPayload(int byteLength, int seed) {
  final bytes = Uint8List(byteLength);
  for (var i = 0; i < byteLength; i++) {
    bytes[i] = (i + seed) & 0xff;
  }
  return bytes;
}

void _expectBinaryPayload(
  Object? actual, {
  required int expectedLength,
  required int seed,
}) {
  expect(actual, isA<Uint8List>());
  final bytes = actual! as Uint8List;
  expect(bytes.length, equals(expectedLength));
  final sampleIndices = <int>[
    0,
    1,
    17,
    expectedLength ~/ 2,
    expectedLength - 2,
    expectedLength - 1,
  ];
  for (final idx in sampleIndices) {
    expect(
      bytes[idx],
      equals((idx + seed) & 0xff),
      reason: 'Mismatch at byte index $idx for seed $seed',
    );
  }
}

Future<void> _deleteRefs(
  Firestore helperFirestore,
  Iterable<DocumentReference<DocumentData>> refs,
  Set<String> trackedPaths,
) async {
  final paths = [for (final ref in refs) ref.path];
  await Future.wait([
    for (final path in paths) helperFirestore.doc(path).delete(),
  ]);
  trackedPaths.removeAll(paths);
}

void main() {
  final target = _E2ETarget.fromEnvironment();
  final runId = '${DateTime.now().microsecondsSinceEpoch}_$pid';
  final collectionName = 'bulk_writer_large_doc_e2e_$runId';

  late Firestore firestore;
  late Firestore helperFirestore;
  final trackedPaths = <String>{};

  DocumentReference<DocumentData> docRef(String id) {
    final ref = firestore.collection(collectionName).doc(id);
    trackedPaths.add(ref.path);
    return ref;
  }

  group('BulkWriter large-document E2E', skip: target.enabled ? null : _skipReason, () {
    setUpAll(() {
      final settings = Settings(
        projectId: target.projectId,
        databaseId: target.databaseId,
        host: target.host,
      );
      firestore = Firestore(settings: settings);
      helperFirestore = Firestore(settings: settings);
    });

    tearDownAll(() async {
      try {
        if (trackedPaths.isNotEmpty) {
          await Future.wait([
            for (final path in trackedPaths.toList())
              helperFirestore.doc(path).delete(),
          ]);
          trackedPaths.clear();
        }
      } finally {
        await Future.wait([firestore.terminate(), helperFirestore.terminate()]);
      }
    });

    group(
      'multi-document 10 MiB byte-budget splitting (Standard & Enterprise)',
      () {
        test(
          'writes 20 x 600 KiB ASCII documents exceeding the 10 MiB batch byte budget',
          () async {
            const docCount = 20;
            final refs = [
              for (var i = 0; i < docCount; i++) docRef('std_ascii_$i'),
            ];

            try {
              final writer = firestore.bulkWriter();
              var resultCount = 0;
              writer.onWriteResult((_, _) {
                resultCount++;
              });

              final writes = <Future<WriteResult>>[];
              for (var i = 0; i < docCount; i++) {
                final payload = _makeTaggedAsciiPayload(
                  _sixHundredKib,
                  'std-$i:',
                  ':end-$i',
                );
                writes.add(
                  writer.set(refs[i], {'payload': payload, 'index': i}),
                );
              }

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(docCount));
              expect(resultCount, equals(docCount));

              for (var i = 0; i < docCount; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data['index'], equals(i));
                final payload = data['payload'] as String;
                expect(payload.length, equals(_sixHundredKib));
                expect(payload.startsWith('std-$i:'), isTrue);
                expect(payload.endsWith(':end-$i'), isTrue);
              }
            } finally {
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );

        test(
          'retries 10 x 900 KiB Uint8List binary documents after ALREADY_EXISTS errors',
          () async {
            const docCount = 10;
            final refs = [
              for (var i = 0; i < docCount; i++) docRef('std_retry_bin_$i'),
            ];

            final pendingDeletes = <Future<void>>[];

            try {
              await Future.wait([
                for (var i = 0; i < docCount; i++)
                  helperFirestore.doc(refs[i].path).set({
                    'placeholder': true,
                    'index': i,
                  }),
              ]);

              final writer = firestore.bulkWriter();
              var errorCount = 0;
              var resultCount = 0;
              final deletedPaths = <String>{};

              writer.onWriteResult((_, _) {
                resultCount++;
              });
              writer.onWriteError((error) {
                errorCount++;
                expect(
                  error.code,
                  equals(FirestoreClientErrorCode.alreadyExists),
                );
                if (deletedPaths.add(error.documentRef.path)) {
                  pendingDeletes.add(
                    helperFirestore
                        .doc(error.documentRef.path)
                        .delete()
                        .then<void>((_) {}, onError: (Object _) {}),
                  );
                }
                return error.failedAttempts < 5;
              });

              final writes = <Future<WriteResult>>[];
              for (var i = 0; i < docCount; i++) {
                final payload = _makeBinaryPayload(_nineHundredKib, i + 11);
                writes.add(
                  writer.create(refs[i], {'payload': payload, 'index': i}),
                );
              }

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(docCount));
              expect(deletedPaths, hasLength(docCount));
              expect(errorCount, greaterThanOrEqualTo(docCount));
              expect(resultCount, equals(docCount));

              for (var i = 0; i < docCount; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data.containsKey('placeholder'), isFalse);
                expect(data['index'], equals(i));
                _expectBinaryPayload(
                  data['payload'],
                  expectedLength: _nineHundredKib,
                  seed: i + 11,
                );
              }
            } finally {
              await Future.wait(pendingDeletes);
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );
      },
    );

    group(
      'Enterprise >1 MiB large-document writes and retries',
      skip: target.enabled && !target.runEnterpriseLargeDocTests
          ? _enterpriseSkipReason
          : null,
      () {
        test(
          'writes 3 x 15.9 MiB ASCII and Unicode documents via default BulkWriter',
          () async {
            final refs = [
              docRef('ent_15_9mib_ascii'),
              docRef('ent_15_9mib_utf8_2b'),
              docRef('ent_15_9mib_utf8_4b'),
            ];
            final specs = [
              (
                prefix: 'ascii0:',
                suffix: ':end0',
                payload: _makeTaggedAsciiPayload(
                  _enterpriseLargeDocUtf8Bytes,
                  'ascii0:',
                  ':end0',
                ),
              ),
              (
                prefix: 'utf8_2b:',
                suffix: ':end1',
                payload: _makeTaggedRepeatedUnitPayload(
                  targetUtf8Bytes: _enterpriseLargeDocUtf8Bytes,
                  unit: 'é',
                  unitUtf8Bytes: 2,
                  prefix: 'utf8_2b:',
                  suffix: ':end1',
                ),
              ),
              (
                prefix: 'utf8_4b:',
                suffix: ':end2',
                payload: _makeTaggedRepeatedUnitPayload(
                  targetUtf8Bytes: _enterpriseLargeDocUtf8Bytes,
                  unit: '😀',
                  unitUtf8Bytes: 4,
                  prefix: 'utf8_4b:',
                  suffix: ':end2',
                ),
              ),
            ];
            final expectedLengths = [for (final s in specs) s.payload.length];

            try {
              final writer = firestore.bulkWriter();
              var resultCount = 0;
              writer.onWriteResult((_, _) {
                resultCount++;
              });

              final writes = <Future<WriteResult>>[
                for (var i = 0; i < refs.length; i++)
                  writer.set(refs[i], {
                    'payload': specs[i].payload,
                    'index': i,
                  }),
              ];

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(refs.length));
              expect(resultCount, equals(refs.length));

              for (var i = 0; i < refs.length; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data['index'], equals(i));
                final payload = data['payload'] as String;
                expect(payload.length, equals(expectedLengths[i]));
                expect(payload.startsWith(specs[i].prefix), isTrue);
                expect(payload.endsWith(specs[i].suffix), isTrue);
              }
            } finally {
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );

        test(
          'writes 3 x 6 MiB Uint8List binary documents splitting under the 10 MiB byte budget',
          () async {
            const docCount = 3;
            final refs = [
              for (var i = 0; i < docCount; i++) docRef('ent_6mib_bin_$i'),
            ];

            try {
              final writer = firestore.bulkWriter();
              var resultCount = 0;
              writer.onWriteResult((_, _) {
                resultCount++;
              });

              final writes = <Future<WriteResult>>[
                for (var i = 0; i < docCount; i++)
                  writer.set(refs[i], {
                    'payload': _makeBinaryPayload(_sixMib, i + 21),
                    'index': i,
                  }),
              ];

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(docCount));
              expect(resultCount, equals(docCount));

              for (var i = 0; i < docCount; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data['index'], equals(i));
                _expectBinaryPayload(
                  data['payload'],
                  expectedLength: _sixMib,
                  seed: i + 21,
                );
              }
            } finally {
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );

        test(
          'writes 3 x 6 MiB ASCII string documents splitting under the 10 MiB byte budget',
          () async {
            const docCount = 3;
            final refs = [
              for (var i = 0; i < docCount; i++) docRef('ent_6mib_ascii_$i'),
            ];

            try {
              final writer = firestore.bulkWriter();
              var resultCount = 0;
              writer.onWriteResult((_, _) {
                resultCount++;
              });

              final writes = <Future<WriteResult>>[
                for (var i = 0; i < docCount; i++)
                  writer.set(refs[i], {
                    'payload': _makeTaggedAsciiPayload(
                      _sixMib,
                      'ascii6-$i:',
                      ':end6-$i',
                    ),
                    'index': i,
                  }),
              ];

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(docCount));
              expect(resultCount, equals(docCount));

              for (var i = 0; i < docCount; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data['index'], equals(i));
                final payload = data['payload'] as String;
                expect(payload.length, equals(_sixMib));
                expect(payload.startsWith('ascii6-$i:'), isTrue);
                expect(payload.endsWith(':end6-$i'), isTrue);
              }
            } finally {
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );

        test(
          'retries 3 x 15.9 MiB string documents after ALREADY_EXISTS errors',
          () async {
            const docCount = 3;
            final refs = [
              for (var i = 0; i < docCount; i++) docRef('ent_retry_15_9mib_$i'),
            ];

            final pendingDeletes = <Future<void>>[];

            try {
              await Future.wait([
                for (var i = 0; i < docCount; i++)
                  helperFirestore.doc(refs[i].path).set({
                    'placeholder': true,
                    'index': i,
                  }),
              ]);

              final writer = firestore.bulkWriter();
              var errorCount = 0;
              var resultCount = 0;
              final deletedPaths = <String>{};

              writer.onWriteResult((_, _) {
                resultCount++;
              });
              writer.onWriteError((error) {
                errorCount++;
                expect(
                  error.code,
                  equals(FirestoreClientErrorCode.alreadyExists),
                );
                if (deletedPaths.add(error.documentRef.path)) {
                  pendingDeletes.add(
                    helperFirestore
                        .doc(error.documentRef.path)
                        .delete()
                        .then<void>((_) {}, onError: (Object _) {}),
                  );
                }
                return error.failedAttempts < 5;
              });

              final writes = <Future<WriteResult>>[
                for (var i = 0; i < docCount; i++)
                  writer.create(refs[i], {
                    'payload': _makeTaggedAsciiPayload(
                      _enterpriseLargeDocUtf8Bytes,
                      'retry15-$i:',
                      ':end15-$i',
                    ),
                    'index': i,
                  }),
              ];

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(docCount));
              expect(deletedPaths, hasLength(docCount));
              expect(errorCount, greaterThanOrEqualTo(docCount));
              expect(resultCount, equals(docCount));

              for (var i = 0; i < docCount; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data.containsKey('placeholder'), isFalse);
                expect(data['index'], equals(i));
                final payload = data['payload'] as String;
                expect(payload.length, equals(_enterpriseLargeDocUtf8Bytes));
                expect(payload.startsWith('retry15-$i:'), isTrue);
                expect(payload.endsWith(':end15-$i'), isTrue);
              }
            } finally {
              await Future.wait(pendingDeletes);
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );

        test(
          'retries 3 x 6 MiB Uint8List binary documents after ALREADY_EXISTS errors',
          () async {
            const docCount = 3;
            final refs = [
              for (var i = 0; i < docCount; i++)
                docRef('ent_retry_6mib_bin_$i'),
            ];

            final pendingDeletes = <Future<void>>[];

            try {
              await Future.wait([
                for (var i = 0; i < docCount; i++)
                  helperFirestore.doc(refs[i].path).set({
                    'placeholder': true,
                    'index': i,
                  }),
              ]);

              final writer = firestore.bulkWriter();
              var errorCount = 0;
              var resultCount = 0;
              final deletedPaths = <String>{};

              writer.onWriteResult((_, _) {
                resultCount++;
              });
              writer.onWriteError((error) {
                errorCount++;
                expect(
                  error.code,
                  equals(FirestoreClientErrorCode.alreadyExists),
                );
                if (deletedPaths.add(error.documentRef.path)) {
                  pendingDeletes.add(
                    helperFirestore
                        .doc(error.documentRef.path)
                        .delete()
                        .then<void>((_) {}, onError: (Object _) {}),
                  );
                }
                return error.failedAttempts < 5;
              });

              final writes = <Future<WriteResult>>[
                for (var i = 0; i < docCount; i++)
                  writer.create(refs[i], {
                    'payload': _makeBinaryPayload(_sixMib, i + 31),
                    'index': i,
                  }),
              ];

              final (results, _) = await (
                Future.wait(writes),
                writer.close(),
              ).wait;
              expect(results, hasLength(docCount));
              expect(deletedPaths, hasLength(docCount));
              expect(errorCount, greaterThanOrEqualTo(docCount));
              expect(resultCount, equals(docCount));

              for (var i = 0; i < docCount; i++) {
                final snap = await helperFirestore.doc(refs[i].path).get();
                expect(snap.exists, isTrue, reason: 'doc $i should exist');
                final data = snap.data()!;
                expect(data.containsKey('placeholder'), isFalse);
                expect(data['index'], equals(i));
                _expectBinaryPayload(
                  data['payload'],
                  expectedLength: _sixMib,
                  seed: i + 31,
                );
              }
            } finally {
              await Future.wait(pendingDeletes);
              await _deleteRefs(helperFirestore, refs, trackedPaths);
            }
          },
        );
      },
    );
  });
}
