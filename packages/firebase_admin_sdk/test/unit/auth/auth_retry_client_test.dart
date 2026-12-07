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

import 'package:firebase_admin_sdk/src/auth/auth_retry_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('AuthRetryClient', () {
    late List<Duration> waits;
    late List<String> bodies;
    late List<Map<String, String>> headers;

    setUp(() {
      waits = [];
      bodies = [];
      headers = [];
    });

    AuthRetryClient retryClient(
      List<http.Response> responses, {
      DateTime Function()? now,
    }) {
      final queue = [...responses];
      return AuthRetryClient(
        MockClient((request) async {
          bodies.add(request.body);
          headers.add(request.headers);
          return queue.removeAt(0);
        }),
        wait: (delay) async => waits.add(delay),
        now: now,
      );
    }

    test('retries a 503 and returns the first success', () async {
      final client = retryClient([
        http.Response('unavailable', 503),
        http.Response('unavailable', 503),
        http.Response('{"users":[]}', 200),
      ]);

      final response = await client.post(
        Uri.parse('https://identitytoolkit.googleapis.com/v1/accounts:lookup'),
        body: '{"localId":["uid"]}',
      );

      expect(response.statusCode, 200);
      expect(response.body, '{"users":[]}');
      expect(bodies, List.filled(3, '{"localId":["uid"]}'));
      expect(waits, [Duration.zero, const Duration(seconds: 1)]);
    });

    test('stops after 4 retries with Node backoff delays', () async {
      final client = retryClient(
        List.generate(5, (_) => http.Response('', 503)),
      );

      final response = await client.get(Uri.parse('https://example.com'));

      expect(response.statusCode, 503);
      expect(bodies, hasLength(5));
      expect(waits, const [
        Duration.zero,
        Duration(seconds: 1),
        Duration(seconds: 2),
        Duration(seconds: 4),
      ]);
    });

    test('does not retry other errors', () async {
      for (final status in [400, 404, 429, 500, 502]) {
        bodies.clear();
        final client = retryClient([http.Response('', status)]);

        final response = await client.get(Uri.parse('https://example.com'));

        expect(response.statusCode, status);
        expect(bodies, hasLength(1));
      }
      expect(waits, isEmpty);
    });

    test('waits for Retry-After in seconds', () async {
      final client = retryClient([
        http.Response('', 503, headers: {'retry-after': '7'}),
        http.Response('', 200),
      ]);

      await client.get(Uri.parse('https://example.com'));

      expect(waits, [const Duration(seconds: 7)]);
    });

    test('waits for Retry-After as an HTTP date', () async {
      final now = DateTime.utc(2026, 12, 2, 4, 40);
      final client = retryClient([
        http.Response(
          '',
          503,
          headers: {'retry-after': ' Wed, 02 Dec 2026 04:40:03 GMT '},
        ),
        http.Response('', 200),
      ], now: () => now);

      await client.get(Uri.parse('https://example.com'));

      expect(waits, [const Duration(seconds: 3)]);
    });

    test(
      'falls back to backoff when Retry-After is not a future delay',
      () async {
        final now = DateTime.utc(2026, 12, 2, 4, 40);
        for (final retryAfter in [
          '0',
          'Wed, 02 Dec 2026 04:39:00 GMT',
          'soon',
        ]) {
          waits.clear();
          final client = retryClient([
            http.Response('', 503, headers: {'retry-after': retryAfter}),
            http.Response('', 503, headers: {'retry-after': retryAfter}),
            http.Response('', 200),
          ], now: () => now);

          await client.get(Uri.parse('https://example.com'));

          expect(waits, [
            Duration.zero,
            const Duration(seconds: 1),
          ], reason: 'Retry-After: $retryAfter');
        }
      },
    );

    test('keeps the caller headers on each retry', () async {
      final client = retryClient([
        http.Response('', 503),
        http.Response('', 200),
      ]);

      await client.post(
        Uri.parse('https://example.com'),
        headers: {
          'content-type': 'application/json',
          'x-goog-user-project': 'p',
        },
        body: '{}',
      );

      expect(headers, hasLength(2));
      for (final sent in headers) {
        expect(sent['content-type'], 'application/json');
        expect(sent['x-goog-user-project'], 'p');
      }
    });

    test('returns the 503 when Retry-After exceeds 60 s', () async {
      final client = retryClient([
        http.Response('', 503, headers: {'retry-after': '61'}),
      ]);

      final response = await client.get(Uri.parse('https://example.com'));

      expect(response.statusCode, 503);
      expect(bodies, hasLength(1));
      expect(waits, isEmpty);
    });

    test('does not close the inner client', () async {
      var closed = false;
      final inner = _CloseTrackingClient(() => closed = true);

      AuthRetryClient(inner).close();

      expect(closed, isFalse);
    });
  });
}

class _CloseTrackingClient extends http.BaseClient {
  _CloseTrackingClient(this.onClose);

  final void Function() onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();

  @override
  void close() => onClose();
}
