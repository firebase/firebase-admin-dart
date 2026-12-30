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

// `Http2Client` is `@experimental` upstream; the `^3.2.0` pin bounds the risk.
// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:io' show gzip;

import 'package:http/http.dart';
import 'package:http2/client.dart';
import 'package:meta/meta.dart';

/// Routes `https` requests over a pooled HTTP/2 transport and everything
/// else over plain HTTP/1.1.
///
/// googleapis_auth sends more than Firebase's own API calls through the
/// `baseClient` it is handed. Credential negotiation can target plain
/// `http` endpoints that speak no HTTP/2 at all: Application Default
/// Credentials on GCE and Cloud Run fetch tokens from
/// `http://metadata.google.internal`, and an external-account
/// (WIF/OIDC) `credential_source` commonly points at a link-local
/// metadata address. [Http2Client] rejects a non-`https` URL outright, so
/// those requests need a transport of their own.
///
/// Requests on the HTTP/2 transport ask for a gzip response unless the caller
/// set `Accept-Encoding` itself, and a gzip response body is inflated before
/// it is returned. `dart:io`'s `HttpClient` does both on its own; [Http2Client]
/// does neither, and API responses are JSON that compresses many times over.
@internal
class Http2WithHttp1FallbackClient extends BaseClient {
  Http2WithHttp1FallbackClient({Http2Client? http2, Client? http1})
    : _http2 = http2 ?? Http2Client(),
      _http1 = http1;

  final Http2Client _http2;

  Client? _http1;
  bool _isClosed = false;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    if (_isClosed) {
      throw ClientException('Client is closed', request.url);
    }
    if (request.url.scheme != 'https') {
      return (_http1 ??= Client()).send(request);
    }
    request.headers.putIfAbsent('accept-encoding', () => 'gzip');
    return _inflateGzip(await _http2.send(request));
  }

  @override
  void close() {
    _isClosed = true;
    _http2.close();
    _http1?.close();
  }
}

/// Inflates [response]'s body when the server compressed it with gzip.
///
/// `content-encoding` and `content-length` both describe the compressed
/// bytes, so neither is passed on with the inflated body.
StreamedResponse _inflateGzip(StreamedResponse response) {
  final encoding = response.headers['content-encoding']?.trim().toLowerCase();
  if (encoding != 'gzip') return response;

  final url = response.request?.url;
  return StreamedResponse(
    response.stream
        .transform(gzip.decoder)
        .handleError(
          (Object error, StackTrace stackTrace) => Error.throwWithStackTrace(
            ClientException('Invalid gzip response body: $error', url),
            stackTrace,
          ),
          test: (error) => error is FormatException,
        ),
    response.statusCode,
    request: response.request,
    headers: {
      for (final MapEntry(:key, :value) in response.headers.entries)
        if (key != 'content-encoding' && key != 'content-length') key: value,
    },
    isRedirect: response.isRedirect,
    persistentConnection: response.persistentConnection,
    reasonPhrase: response.reasonPhrase,
  );
}
