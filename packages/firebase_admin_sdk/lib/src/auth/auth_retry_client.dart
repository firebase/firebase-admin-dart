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

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:meta/meta.dart';

/// Retries Auth requests that fail with HTTP 503, like the default retry
/// policy of the Node.js Admin SDK (`defaultRetryConfig` in
/// `src/utils/api-request.ts`).
///
/// A request is retried up to [maxRetries] times. The delay before a retry is
/// the response's `Retry-After` header when it is set, otherwise 0 s, 1 s,
/// 2 s, 4 s. A delay above [maxDelay] stops the retries and returns the 503.
///
/// It buffers the request body to resend it, which suits Auth's small JSON
/// bodies but not streamed uploads.
///
/// [close] does not close the inner client, which belongs to the caller.
@internal
class AuthRetryClient extends http.BaseClient {
  AuthRetryClient(
    this._inner, {
    @visibleForTesting Future<void> Function(Duration delay)? wait,
    @visibleForTesting DateTime Function()? now,
  }) : _wait = wait ?? Future<void>.delayed,
       _now = now ?? DateTime.now;

  static const int maxRetries = 4;
  static const Duration maxDelay = Duration(seconds: 60);
  static const double _backOffFactorSeconds = 0.5;
  static const Set<int> _retryableStatusCodes = {503};

  final http.Client _inner;
  final Future<void> Function(Duration delay) _wait;
  final DateTime Function() _now;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().toBytes();
    for (var attempt = 0; ; attempt++) {
      final response = await _inner.send(_copy(request, body));
      if (attempt >= maxRetries ||
          !_retryableStatusCodes.contains(response.statusCode)) {
        return response;
      }
      final delay = _retryDelay(response, attempt);
      if (delay > maxDelay) return response;
      await response.stream.drain<void>();
      await _wait(delay);
    }
  }

  Duration _retryDelay(http.BaseResponse response, int attempt) {
    final retryAfter = response.headers['retry-after'];
    if (retryAfter != null) {
      final fromHeader = _parseRetryAfter(retryAfter);
      if (fromHeader != null && fromHeader > Duration.zero) return fromHeader;
    }
    if (attempt == 0) return Duration.zero;
    final seconds = (1 << attempt) * _backOffFactorSeconds;
    final delay = Duration(milliseconds: (seconds * 1000).round());
    return delay > maxDelay ? maxDelay : delay;
  }

  Duration? _parseRetryAfter(String value) {
    final trimmed = value.trim();
    final seconds = int.tryParse(trimmed);
    if (seconds != null) return Duration(seconds: seconds);
    try {
      return parseHttpDate(trimmed).difference(_now());
    } on FormatException {
      return null;
    }
  }

  static http.BaseRequest _copy(http.BaseRequest request, List<int> body) {
    return http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection
      ..bodyBytes = body;
  }
}
