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
import 'package:google_cloud_firestore/src/firestore_http_client.dart';
import 'package:http/http.dart';
import 'package:http2/client.dart';
import 'package:test/test.dart';

import 'fixtures/helpers.dart';
import 'fixtures/http2_test_server.dart';

/// Records the requests it is given and answers them without any network I/O,
/// standing in for whichever half of the transport a request was routed to.
class _RecordingClient extends BaseClient {
  final List<Uri> requests = <Uri>[];
  bool closed = false;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    requests.add(request.url);
    return StreamedResponse(const Stream.empty(), 200, request: request);
  }

  @override
  void close() => closed = true;
}

void main() {
  group('Http2WithHttp1FallbackClient', () {
    test('routes plain http requests away from the HTTP/2 transport', () async {
      // ADC on GCE and Cloud Run fetches tokens over plain http.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response
          ..statusCode = 200
          ..write('ok');
        request.response.close();
      });

      final client = Http2WithHttp1FallbackClient();
      addTearDown(client.close);

      final response = await client.get(
        Uri.http('${server.address.host}:${server.port}', '/token'),
      );

      expect(response.statusCode, 200);
      expect(response.body, 'ok');
    });

    test('spreads concurrent requests over pooled connections', () {
      final client = Http2WithHttp1FallbackClient();
      addTearDown(client.close);

      expect(client.http2.maxStreamsPerConnection, 10);
      expect(client.http2.maxIdleConnections, 10);
    });

    test('sends https requests over the HTTP/2 transport', () async {
      final http1 = _RecordingClient();
      final client = Http2WithHttp1FallbackClient(http1: http1);
      addTearDown(client.close);

      // Nothing is listening, so failing to dial proves it took the HTTP/2 leg.
      await expectLater(
        client.get(Uri.https('localhost:1', '/')),
        throwsA(isA<ClientException>()),
      );
      expect(http1.requests, isEmpty);
    });

    test('close() closes both transports', () async {
      final http1 = _RecordingClient();
      final client = Http2WithHttp1FallbackClient(http1: http1);

      // Force the lazily created fallback into existence before closing.
      await client.get(Uri.http('localhost:1', '/'));
      client.close();

      expect(http1.closed, isTrue);
      await expectLater(
        client.get(Uri.https('localhost:1', '/')),
        throwsA(
          isA<ClientException>().having(
            (e) => e.message,
            'message',
            contains('already closed'),
          ),
        ),
      );
    });

    group('response compression', () {
      const json = '{"documents":["a","b"]}';

      Future<Http2TestServer> startServer(
        Http2TestResponse Function(Map<String, String> requestHeaders) respond,
      ) async {
        final server = await Http2TestServer.start(respond);
        addTearDown(server.close);
        return server;
      }

      Http2WithHttp1FallbackClient createClient() {
        final client = Http2WithHttp1FallbackClient(
          // The test server's certificate is self-signed.
          // ignore: experimental_member_use
          http2: Http2Client(onBadCertificate: (_) => true),
        );
        addTearDown(client.close);
        return client;
      }

      test('asks for gzip on requests over the HTTP/2 transport', () async {
        final server = await startServer(
          (_) => Http2TestResponse(utf8.encode(json)),
        );

        await createClient().get(server.url());

        expect(server.requests.single['accept-encoding'], 'gzip');
      });

      test('keeps an Accept-Encoding header the caller set', () async {
        final server = await startServer(
          (_) => Http2TestResponse(utf8.encode(json)),
        );

        await createClient().get(
          server.url(),
          headers: {'Accept-Encoding': 'identity'},
        );

        expect(server.requests.single['accept-encoding'], 'identity');
      });

      test('inflates a gzip response body', () async {
        final compressed = gzip.encode(utf8.encode(json));
        final server = await startServer(
          (_) => Http2TestResponse(
            compressed,
            headers: {
              'content-type': 'application/json',
              'content-encoding': 'gzip',
              'content-length': '${compressed.length}',
            },
          ),
        );

        final response = await createClient().send(
          Request('GET', server.url()),
        );
        final body = await response.stream.toBytes();

        expect(utf8.decode(body, allowMalformed: true), json);
        // Both describe the compressed bytes, which the caller never sees.
        expect(response.headers, isNot(contains('content-encoding')));
        expect(response.headers, isNot(contains('content-length')));
        expect(response.contentLength, isNull);
        expect(response.headers['content-type'], 'application/json');
      });

      test('inflates a gzip response the caller asked for itself', () async {
        // A caller that negotiates compression itself still gets plain bytes.
        final server = await startServer(
          (_) => Http2TestResponse(
            gzip.encode(utf8.encode(json)),
            headers: {'content-encoding': 'gzip'},
          ),
        );

        final response = await createClient().get(
          server.url(),
          headers: {'Accept-Encoding': 'gzip'},
        );

        expect(server.requests.single['accept-encoding'], 'gzip');
        expect(response.body, json);
      });

      test('returns an empty body marked as gzip as empty', () async {
        final server = await startServer(
          (_) => Http2TestResponse(
            const [],
            headers: {'content-encoding': 'gzip'},
            status: 304,
          ),
        );

        final response = await createClient().get(server.url());

        expect(response.statusCode, 304);
        expect(response.bodyBytes, isEmpty);
      });

      test('reports a body that is not valid gzip as a ClientException', () {
        final serverFuture = startServer(
          (_) => Http2TestResponse(
            utf8.encode(json),
            headers: {'content-encoding': 'gzip'},
          ),
        );

        expect(
          serverFuture.then((server) => createClient().get(server.url())),
          throwsA(
            isA<ClientException>().having(
              (e) => e.message,
              'message',
              contains('Invalid gzip response body'),
            ),
          ),
        );
      });

      test('leaves a response that is not compressed as it is', () async {
        final server = await startServer(
          (_) => Http2TestResponse(
            utf8.encode(json),
            headers: {'content-length': '${utf8.encode(json).length}'},
          ),
        );

        final response = await createClient().get(server.url());

        expect(response.body, json);
        expect(response.headers['content-length'], '${json.length}');
      });
    });
  });

  group('FirestoreHttpClient', () {
    FirestoreHttpClient createClient() => FirestoreHttpClient(
      // The key is not registered with Google, so creating the auth client
      // fails: offline at the token request, online with `invalid_grant`.
      credential: Credential.fromServiceAccountParams(
        privateKey: mockPrivateKey,
        email: 'test@$mockProjectId.iam.gserviceaccount.com',
        projectId: mockProjectId,
      ),
      // Ignore FIRESTORE_EMULATOR_HOST so the production client is used.
      settings: const Settings(
        projectId: mockProjectId,
        environmentOverride: {},
      ),
    );

    test('close() does not create a client that was never used', () async {
      final client = createClient();

      await expectLater(client.close(), completes);
    });

    test('close() can be called more than once', () async {
      final client = createClient();

      await client.close();
      await expectLater(client.close(), completes);
    });

    test('rejects requests after close()', () async {
      final client = createClient();
      await client.close();

      await expectLater(
        client.v1((api, projectId) async => projectId),
        throwsA(isA<StateError>()),
      );
    });
  });
}
