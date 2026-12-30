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

import 'package:http2/transport.dart';

/// What [Http2TestServer] answers a request with.
class Http2TestResponse {
  Http2TestResponse(this.body, {this.headers = const {}, this.status = 200});

  final List<int> body;
  final Map<String, String> headers;
  final int status;
}

/// A loopback HTTP/2 server over TLS, for tests that need a real `Http2Client`
/// to complete a request.
///
/// Its certificate is self-signed, so the client under test has to be built
/// with `onBadCertificate: (_) => true`.
class Http2TestServer {
  Http2TestServer._(this._server, this._respond) {
    _server.listen((socket) {
      final connection = ServerTransportConnection.viaSocket(socket);
      _connections.add(connection);
      connection.incomingStreams.listen(_handle, onError: (Object _) {});
    }, onError: (Object _) {});
  }

  /// Starts a server that answers every request with what [respond] returns
  /// for that request's headers.
  static Future<Http2TestServer> start(
    Http2TestResponse Function(Map<String, String> requestHeaders) respond,
  ) async {
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(_certificate))
      ..usePrivateKeyBytes(utf8.encode(_privateKey))
      ..setAlpnProtocols(['h2'], true);
    final server = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    return Http2TestServer._(server, respond);
  }

  final SecureServerSocket _server;
  final Http2TestResponse Function(Map<String, String>) _respond;
  final _connections = <ServerTransportConnection>[];

  /// The headers of every request received so far, pseudo-headers included.
  final List<Map<String, String>> requests = [];

  Uri url([String path = '/']) =>
      Uri.https('${_server.address.address}:${_server.port}', path);

  void _handle(ServerTransportStream stream) {
    final headers = <String, String>{};
    stream.incomingMessages.listen(
      (message) {
        if (message is HeadersStreamMessage) {
          for (final header in message.headers) {
            headers[ascii.decode(header.name)] = ascii.decode(header.value);
          }
        }
      },
      onDone: () {
        requests.add(headers);
        final response = _respond(headers);
        stream
          ..sendHeaders([
            Header.ascii(':status', '${response.status}'),
            for (final MapEntry(:key, :value) in response.headers.entries)
              Header.ascii(key, value),
          ])
          ..sendData(response.body, endStream: true);
      },
      onError: (Object _) {},
    );
  }

  Future<void> close() async {
    for (final connection in _connections) {
      unawaited(connection.terminate().catchError((Object _) {}));
    }
    await _server.close();
  }
}

// Self-signed, for `localhost` and `127.0.0.1`, and used nowhere else.
const _certificate = '''
-----BEGIN CERTIFICATE-----
MIIDBjCCAe6gAwIBAgIUAutIXtX2jUlSOUEJ2X4BZre2EFswDQYJKoZIhvcNAQEL
BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTIzMDEzNDYyN1oYDzIxMjYx
MjA2MTM0NjI3WjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwggEiMA0GCSqGSIb3DQEB
AQUAA4IBDwAwggEKAoIBAQCosA7wflHLCNnD2Z8qWABgrb87/d6yDUiJy9+7Oo3T
wQS9nkVWrxQpCuzn+LyidX44t0cysKUReRmUvTW1A+mv4HBVw9x01C43HLkMAPNN
VOjaScCQH5VHeP4fOjlZQZeXyvdSmWjrSm5FRkUXnV+yZyZmC/pwt5sk9MdgNUa+
wxB9DOUyzf4hzQWg7PZtGOxbN2/5EXGambONxTmclGyJRtKQ4r6582+A0whRZGPn
Ox3XaNAVEVPJi131tru5qXJkqD19ehH0ERUGynW9+MsJYTCRLmfoKYaU1X3s3vC4
eoOExVaV+MtfIkC5m6HZA9YdAWmHy4xYV64OfYrpwXfTAgMBAAGjTjBMMB0GA1Ud
DgQWBBRz/2KCHViDcU5AkPeAE1UWidHjpjAPBgNVHRMBAf8EBTADAQH/MBoGA1Ud
EQQTMBGCCWxvY2FsaG9zdIcEfwAAATANBgkqhkiG9w0BAQsFAAOCAQEASBPBeus9
cdR7YnO1T9Jyy6e5qOymRppUOnoqUpuBMFwY3KWiuB0YUDBKhFactntAiI7hYukc
vnsK4/V8A96CvpboAjtY/B38TdonjgCvSxdJN6cP1cukEahy/6ta2ERF9L8nkMRc
QCksqNxFZtsL+1qwEb12SWbPN26WB4B1alVn7zKEF1NdoqAtzBtaSUtiVLa5RIkr
WDgkQp26vpYR1WB+HU5unsDRGNj6tJ4DmR3g3y39zspbnDZGX9bLrSnM3BdOlId5
nRRf10PLNJ6QAcw48S3sQTXSDKblgTjPuiNfGe6PgsaJ8DCqvxsQDjIyDnfSG4V2
hR4f9N9XcvsEPg==
-----END CERTIFICATE-----
''';

const _privateKey = '''
-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCosA7wflHLCNnD
2Z8qWABgrb87/d6yDUiJy9+7Oo3TwQS9nkVWrxQpCuzn+LyidX44t0cysKUReRmU
vTW1A+mv4HBVw9x01C43HLkMAPNNVOjaScCQH5VHeP4fOjlZQZeXyvdSmWjrSm5F
RkUXnV+yZyZmC/pwt5sk9MdgNUa+wxB9DOUyzf4hzQWg7PZtGOxbN2/5EXGambON
xTmclGyJRtKQ4r6582+A0whRZGPnOx3XaNAVEVPJi131tru5qXJkqD19ehH0ERUG
ynW9+MsJYTCRLmfoKYaU1X3s3vC4eoOExVaV+MtfIkC5m6HZA9YdAWmHy4xYV64O
fYrpwXfTAgMBAAECggEAAbWG8TjWa1AzpKBX1H3/wvr/rQPtdbBcw8ilA6icN0EF
Y0ZvPWmYsrHBpLgIcTzvgnOY7RKNGZg4giFIogTgIUAM41GQsj5UGYrY9R4tWOM7
WLrWkJ9BS/AV4wsb+aOIfak4yEV1oqymYV1M5ehaR9xzryT/7JRvpfg07OydQuGC
2OuUw3Xaw6eENtW8CU9Ap/L+pj28kCqcmISWgXLOI03ocEvbV0EfcgdmrOrhBqfj
CiB9Hr9j6ZQvLyjNsbeGhK2fxLZCaxFoiwmmjNdxf+OHRcso7P/0LC8ZWFMDFk/k
/z9/bMy7aAYs+6WDBWqsXGNpWKqNlu6XM4aymWVjAQKBgQDd774ep/XsqATlXAHb
kQZQ9JbmfwIohvgLzvumWfcE3kb2grPtm7uQ8PbUjIph+NBp3Z15ZutotAQImEqR
YZlUG42fVU7UIvy1H5cf3Oq7UzqKnNKAXQm8VNQFP3Vkrj+vfl5ztWASikeexML5
vNZkEtH2UlcfDH4yRa36oNN+EQKBgQDClBUQ754me/ycR0Bb/9ET/2+6WYZ+UaLn
T0t+bUpJja45RyETxiLHwad/Nl9tSphQgCUTHoeXbu/oH72SPWA4bITa8WlDeT4p
wVe8PlvPMquZG4R+nUqEzJ+5q7uCRsRY+2p7b/UsM9vJWarnwIlKTiDm12vYrO/L
KTw8+L4DowKBgGlKeDQrEy03eTsnL2pvn0OBBqZL00ZO4hcYF6OQQvT4T0pcL+im
XZIh/7hPBMf+N0JCdZdHEKAX52H8fkQCva99cu8IleFmx+VWG2hucp50me1xAR0N
BrVmuT/UH2mokWY82aqjffTNzbSxPJ8my7+mfh4Samq8jpJjJGsnKa9BAoGAOxOu
2beG8vROHDzd45DmMAYsLA4mcY/jwAspRrd0CKUFsspP1qsfwDqh2lPt4Ub2u+pM
V2O7k1TRbk7ExfPwlPEN3VPSu/PB1fen5bWhNmWSCCh8r9yd1XgzPrJPehx2XPXo
vJWfgM41+wpIg5jHllHmV3AshFrta2eXrINxXbUCgYAVe0L/Pl0N0TLXmfKH4i8J
RX6ev3z/a3QpywiHytVwh/olmXyyX71gf8KyuSs693Yb3DcYn4HgItWGKNliQXfw
stk6yWagvw4YizNrws8naXcyhs9dLW7Er689bMS6eSAXxduY8jxdfQespLwUaODG
+krgrzBiyxm5OqRReH211w==
-----END PRIVATE KEY-----
''';
