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

import 'package:google_cloud_firestore/src/firestore_exception.dart';
import 'package:google_cloud_rpc/exceptions.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

FirestoreClientErrorCode _codeFor(
  int statusCode,
  String status,
  String message,
) {
  final body = jsonEncode({
    'error': {'code': statusCode, 'message': message, 'status': status},
  });
  final exception = ServiceException.fromHttpResponse(
    http.Response(body, statusCode),
    body,
  );
  try {
    handleFirestoreException(exception, StackTrace.current);
  } on FirestoreException catch (error) {
    return error.errorCode;
  }
}

void main() {
  group('handleFirestoreException', () {
    test('maps a 409 ALREADY_EXISTS from the emulator to already-exists', () {
      expect(
        _codeFor(
          409,
          'ALREADY_EXISTS',
          'entity already exists: EntityRef[...]',
        ),
        FirestoreClientErrorCode.alreadyExists,
      );
    });

    test('maps a 409 ABORTED to aborted', () {
      expect(
        _codeFor(409, 'ABORTED', 'Transaction lock timeout.'),
        FirestoreClientErrorCode.aborted,
      );
    });

    test('maps a 409 ALREADY_EXISTS from production to already-exists', () {
      expect(
        _codeFor(
          409,
          'ALREADY_EXISTS',
          'Document already exists: projects/p/databases/(default)/documents/c/d',
        ),
        FirestoreClientErrorCode.alreadyExists,
      );
    });
  });
}
