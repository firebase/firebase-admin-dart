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

part of 'firestore.dart';

class _BatchGetResponse<T> {
  _BatchGetResponse(this.result, this.transaction);

  List<DocumentSnapshot<T>> result;
  String? transaction;
}

class _DocumentReader<T> {
  _DocumentReader({
    required this.firestore,
    required List<DocumentReference<T>> documents,
    required this.fieldMask,
    this.transactionId,
    this.readTime,
    this.transactionOptions,
  }) : // A copy: the request is built after an await, by which point the
       // caller may have changed its list.
       documents = [...documents],
       assert(
         [transactionId, readTime, transactionOptions].nonNulls.length <= 1,
         'Only transactionId or readTime or transactionOptions must be provided. transactionId = $transactionId, readTime = $readTime, transactionOptions = $transactionOptions',
       ),
       assert(
         transactionOptions == null || documents.isNotEmpty,
         'Starting a transaction needs at least one document: with none, no request is sent and no transaction ID comes back.',
       );

  String? _retrievedTransactionId;
  final Firestore firestore;
  final List<DocumentReference<T>> documents;
  final List<FieldPath>? fieldMask;
  final String? transactionId;
  final Timestamp? readTime;
  final firestore_v1.TransactionOptions? transactionOptions;
  // Built on first use, after [_get] has resolved the project ID.
  late final Set<String> _outstandingDocuments = documents
      .map((e) => e._formattedName)
      .toSet();
  final _retreivedDocuments = <String, DocumentSnapshot<DocumentData>>{};

  /// Invokes the BatchGetDocuments RPC and returns the results.
  Future<List<DocumentSnapshot<T>>> get() async {
    return _get().then((value) => value.result);
  }

  Future<_BatchGetResponse<T>> _get() async {
    if (firestore._initializeIfNeeded() case final pending?) {
      await pending;
    }
    await _fetchDocuments();

    // BatchGetDocuments doesn't preserve document order. We use the request
    // order to sort the resulting documents.
    final orderedDocuments = <DocumentSnapshot<T>>[];

    for (final docRef in documents) {
      final document = _retreivedDocuments[docRef._formattedName];
      if (document != null) {
        // Recreate the DocumentSnapshot with the DocumentReference
        // containing the original converter.
        final finalDoc = _DocumentSnapshotBuilder(docRef)
          ..fieldsProto = document._fieldsProto
          ..createTime = document.createTime
          ..readTime = document.readTime
          ..updateTime = document.updateTime;

        orderedDocuments.add(finalDoc.build());
      } else {
        throw StateError('Did not receive document for "${docRef.path}".');
      }
    }
    return _BatchGetResponse<T>(orderedDocuments, _retrievedTransactionId);
  }

  Future<void> _fetchDocuments() async {
    if (_outstandingDocuments.isEmpty) return;

    // Each attempt only requests documents still outstanding from the
    // previous one, since already-received documents are removed below.
    var resultCount = 0;

    await const RetryOptions(maxAttempts: 5).retry(
      () async {
        // A prior failed attempt may have already fetched every outstanding
        // document before erroring; nothing left to (re)request.
        if (_outstandingDocuments.isEmpty) return;

        resultCount = 0;

        final request = firestore_v1.BatchGetDocumentsRequest(
          database: firestore._formattedDatabaseName,
          documents: _outstandingDocuments.toList(),
          mask: fieldMask.let((fieldMask) {
            return firestore_v1.DocumentMask(
              fieldPaths: fieldMask.map((e) => e._formattedName).toList(),
            );
          }),
          transaction: transactionId.let(base64Decode),
          newTransaction: transactionOptions,
          readTime: readTime?._toProto().timestampValue,
        );

        final documents = await firestore._firestoreClient.v1((
          api,
          projectId,
        ) async {
          return api.batchGetDocuments(request);
        });

        await for (final response in documents) {
          DocumentSnapshot<DocumentData>? documentSnapshot;

          if (response.transaction.isNotEmpty) {
            _retrievedTransactionId = base64Encode(response.transaction);
          }

          final found = response.found;
          if (found != null) {
            documentSnapshot = DocumentSnapshot._fromDocument(
              found,
              response.readTime,
              firestore,
            );
          } else if (response.missing != null && response.missing!.isNotEmpty) {
            final missing = response.missing!;
            documentSnapshot = DocumentSnapshot._missing(
              missing,
              response.readTime,
              firestore,
            );
          }

          if (documentSnapshot != null) {
            final path = documentSnapshot.ref._formattedName;
            _outstandingDocuments.remove(path);
            _retreivedDocuments[path] = documentSnapshot;
            resultCount++;
          }
        }
      },
      retryIf: (error) => switch (error) {
        FirestoreException(:final errorCode) =>
          // Transactional reads are retried via the transaction runner
          transactionId == null &&
              transactionOptions == null &&
              // Only retry if we made progress
              resultCount > 0 &&
              // Don't retry permanent errors
              StatusCode.batchGetRetryCodes.contains(errorCode.statusCode),
        // A dropped connection (see `retryOnConnectionError`). Each attempt
        // only requests the documents still outstanding, so retrying is safe
        // whether or not some were already received.
        http.ClientException() =>
          transactionId == null && transactionOptions == null,
        _ => false,
      },
      onRetry: backOffHardOnResourceExhausted,
    );
  }
}
