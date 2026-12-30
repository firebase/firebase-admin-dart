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

import 'package:google_cloud/constants.dart' as google_cloud;
import 'package:google_cloud/google_cloud.dart' as google_cloud;
import 'package:google_cloud_firestore_v1/firestore.dart' as firestore_v1;
import 'package:googleapis_auth/auth_io.dart' as googleapis_auth;
import 'package:http/http.dart';
import 'package:http2/client.dart';
import 'package:meta/meta.dart';

import '../google_cloud_firestore.dart';
import 'environment.dart';
import 'firestore_exception.dart';

/// Internal HTTP request implementation that wraps a stream.
///
/// This is used by [EmulatorClient] to create modified requests with
/// updated headers while preserving the request body stream.
class _RequestImpl extends BaseRequest {
  _RequestImpl(super.method, super.url, [Stream<List<int>>? stream])
    : _stream = stream ?? const Stream.empty();

  final Stream<List<int>> _stream;

  @override
  ByteStream finalize() {
    super.finalize();
    return ByteStream(_stream);
  }
}

/// HTTP client wrapper that adds custom headers to every outgoing Firestore
/// request.
///
/// Used to attach [Settings.headers] (e.g. usage-tracking headers set by a
/// caller like the Firebase Admin SDK) without altering how the underlying
/// client authenticates requests.
///
/// Values are appended (space-joined) onto any existing header of the same
/// name rather than replacing it, since the transport layer
/// (`package:google_cloud_rpc`) already sets its own `X-Goog-Api-Client`
/// value identifying this library — matching the multi-token convention
/// that header uses (e.g. `gl-dart/3.9 gax/1.0 gccl/0.5 fire-admin/0.5`).
@internal
class FirestoreRequestClient extends BaseClient
    implements googleapis_auth.AuthClient {
  FirestoreRequestClient(this._client, this._headers);

  final googleapis_auth.AuthClient _client;
  final Map<String, String> _headers;

  @override
  googleapis_auth.AccessCredentials get credentials => _client.credentials;

  @override
  Future<StreamedResponse> send(BaseRequest request) {
    for (final entry in _headers.entries) {
      final existing = request.headers[entry.key];
      request.headers[entry.key] = existing == null
          ? entry.value
          : '$existing ${entry.value}';
    }
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

/// HTTP client wrapper that adds Firebase emulator authentication.
///
/// This client wraps another HTTP client and automatically adds the
/// `Authorization: Bearer owner` header to all requests, which is required
/// when communicating with Firebase emulators (Auth, Firestore, etc.).
///
/// Firebase emulators expect this specific bearer token to grant full
/// admin privileges for local development and testing.
@internal
class EmulatorClient extends BaseClient implements googleapis_auth.AuthClient {
  EmulatorClient(this.client);

  final Client client;

  @override
  googleapis_auth.AccessCredentials get credentials =>
      throw UnimplementedError();

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    final modifiedRequest = _RequestImpl(
      request.method,
      request.url,
      request.finalize(),
    );
    modifiedRequest.headers.addAll(request.headers);
    modifiedRequest.headers['Authorization'] = 'Bearer owner';

    return client.send(modifiedRequest);
  }

  @override
  void close() => client.close();
}

/// Routes `https` requests over a pooled HTTP/2 transport and everything
/// else over plain HTTP/1.1.
///
/// googleapis_auth sends more than Firestore's own API calls through the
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
  Http2WithHttp1FallbackClient({Http2Client? http2, this._http1})
    : _http2 =
          http2 ??
          Http2Client(
            maxStreamsPerConnection: _maxStreamsPerConnection,
            maxIdleConnections: _maxIdleConnections,
          );

  /// Streams multiplexed onto one HTTP/2 connection before another is dialed.
  ///
  /// Lower than `Http2Client`'s default of 100, so concurrent requests spread
  /// over more than one connection. Chosen by measurement: 20 parallel reads
  /// of a 5,000-document collection ran close to HTTP/1.1 at 10, and slower
  /// with all 20 on one connection.
  static const _maxStreamsPerConnection = 10;

  /// Idle connections the pool keeps open after a burst of requests drains.
  ///
  /// The pool measures idle capacity in streams, so 10 connections of 10
  /// streams keep the same 100 idle slots as `Http2Client`'s defaults (one
  /// connection of 100). Without it, every burst above 10 concurrent requests
  /// would dial its extra connections again.
  static const _maxIdleConnections = 10;

  final Http2Client _http2;

  /// For testing: the HTTP/2 transport requests are routed to.
  @visibleForTesting
  Http2Client get http2 => _http2;

  Client? _http1;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    if (request.url.scheme != 'https') {
      return (_http1 ??= Client()).send(request);
    }
    request.headers.putIfAbsent('accept-encoding', () => 'gzip');
    return _inflateGzip(await _http2.send(request));
  }

  @override
  void close() {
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

/// HTTP client wrapper for Firestore API operations.
///
/// Provides authenticated API access with automatic project ID discovery.
class FirestoreHttpClient {
  FirestoreHttpClient({
    required this.credential,
    required this._settings,
    @visibleForTesting Future<String> Function()? computeProjectId,
  }) : _computeProjectId = computeProjectId ?? google_cloud.computeProjectId;

  final Credential credential;
  final Settings _settings;

  /// The async discovery strategies (gcloud CLI, metadata server).
  final Future<String> Function() _computeProjectId;

  String? _cachedProjectId;

  /// The in-flight async discovery, shared by concurrent callers.
  ///
  /// It never completes with an error: a failure is carried as a value and
  /// rethrown by each caller. Dart doesn't deliver a future's error to a
  /// listener in another error zone, so a failing shared future would leave a
  /// caller in a different `runZonedGuarded` waiting forever.
  Future<(String?, Object?, StackTrace?)>? _pendingProjectId;

  String? get cachedProjectId => _cachedProjectId;

  /// Synchronously resolves the project ID from settings, credentials,
  /// environment variables, or the credentials file, without any network I/O.
  ///
  /// Checks (in order): [cachedProjectId], Zone env ([envSymbol]),
  /// [Settings.environmentOverride], [Settings.projectId],
  /// [Credential.serviceAccountCredentials], real environment variables, then
  /// the credentials file at `GOOGLE_APPLICATION_CREDENTIALS`.
  ///
  /// Returns `null` when only async strategies (gcloud CLI, metadata server)
  /// could succeed; those are handled by [resolveProjectId] and cached in
  /// [cachedProjectId].
  String? getProjectId() {
    if (_cachedProjectId != null) return _cachedProjectId;

    final zoneEnv = Zone.current[envSymbol] as Map<String, String>?;
    String? discovered;

    if (zoneEnv != null) {
      for (final envKey in google_cloud.projectIdEnvironmentVariableOptions) {
        final value = zoneEnv[envKey];
        if (value != null && value.isNotEmpty) {
          discovered = value;
          break;
        }
      }
    } else {
      final envOverride = _settings.environmentOverride;
      if (envOverride != null) {
        for (final envKey in google_cloud.projectIdEnvironmentVariableOptions) {
          final value = envOverride[envKey];
          if (value != null && value.isNotEmpty) {
            discovered = value;
            break;
          }
        }
      }
    }

    discovered ??=
        _settings.projectId ?? credential.serviceAccountCredentials?.projectId;

    if (discovered == null &&
        zoneEnv == null &&
        _settings.environmentOverride == null) {
      discovered =
          google_cloud.projectIdFromEnvironmentVariables() ??
          google_cloud.projectIdFromCredentialsFile();
    }

    return discovered != null ? (_cachedProjectId = discovered) : null;
  }

  /// Gets the Firestore API host URL.
  ///
  /// `FIRESTORE_EMULATOR_HOST` takes precedence over [Settings.host], since it
  /// is the documented way to redirect the SDK at an emulator. Otherwise the
  /// scheme follows [Settings.ssl], which lets a custom [Settings.host] be
  /// reached over plain HTTP.
  @internal
  @visibleForTesting
  Uri get firestoreApiHost {
    final emulatorHost = Environment.getFirestoreEmulatorHost(
      _settings.environmentOverride,
    );

    if (emulatorHost != null) {
      return Uri.http(emulatorHost, '/');
    }

    final host = _settings.host ?? 'firestore.googleapis.com';
    return _settings.ssl ? Uri.https(host, '/') : Uri.http(host, '/');
  }

  /// Checks if the Firestore emulator is enabled via environment variable.
  bool get _isUsingEmulator =>
      Environment.isFirestoreEmulatorEnabled(_settings.environmentOverride);

  /// Lazy-initialized HTTP client that's cached for reuse.
  ///
  /// Nullable rather than `late final` so [close] can tell whether a client
  /// was ever created, without creating one (and resolving credentials) just
  /// to close it.
  Future<googleapis_auth.AuthClient>? _clientFuture;

  Future<googleapis_auth.AuthClient> get _client {
    if (_closeFuture != null) {
      throw StateError('FirestoreHttpClient has already been closed.');
    }
    return _clientFuture ??= _createClient();
  }

  // googleapis_auth never closes a caller-supplied baseClient.
  Http2WithHttp1FallbackClient? _transport;

  /// Creates the appropriate HTTP client based on emulator configuration.
  Future<googleapis_auth.AuthClient> _createClient() async {
    final client = await _createBaseClient();

    final headers = _settings.headers;
    if (headers == null || headers.isEmpty) return client;

    return FirestoreRequestClient(client, Map.unmodifiable(headers));
  }

  Future<googleapis_auth.AuthClient> _createBaseClient() async {
    if (_isUsingEmulator) {
      // Plain HTTP/1.1, matching nodejs-firestore's REST mode for the emulator.
      return EmulatorClient(Client());
    }

    final transport = Http2WithHttp1FallbackClient();
    _transport = transport;

    final serviceAccountCreds = credential.serviceAccountCredentials;
    if (serviceAccountCreds != null) {
      return googleapis_auth.clientViaServiceAccount(serviceAccountCreds, [
        'https://www.googleapis.com/auth/cloud-platform',
      ], baseClient: transport);
    }

    return googleapis_auth.clientViaApplicationDefaultCredentials(
      scopes: ['https://www.googleapis.com/auth/cloud-platform'],
      baseClient: transport,
    );
  }

  /// Resolves the project ID, falling back to the async strategies (gcloud
  /// CLI, metadata server) when [getProjectId] finds none, and caches it in
  /// [cachedProjectId].
  ///
  /// Concurrent callers share one discovery. A failed discovery is not cached,
  /// so the next call tries again. Throws a [StateError] once [close] has been
  /// called, like every request, instead of starting a discovery.
  Future<String> resolveProjectId() async {
    if (_closeFuture != null) {
      throw StateError('FirestoreHttpClient has already been closed.');
    }

    final known = getProjectId();
    if (known != null) return known;

    final pending = _pendingProjectId ??= Future.sync(_computeProjectId).then(
      (projectId) => (_cachedProjectId = projectId, null, null),
      onError: (Object error, StackTrace stackTrace) =>
          (null, error, stackTrace),
    );
    try {
      final (projectId, error, stackTrace) = await pending;
      if (error != null) Error.throwWithStackTrace(error, stackTrace!);
      return projectId!;
    } finally {
      if (identical(_pendingProjectId, pending)) _pendingProjectId = null;
    }
  }

  Future<R> _run<R>(
    Future<R> Function(googleapis_auth.AuthClient client, String projectId) fn,
  ) async {
    final client = await _client;
    final projectId = await resolveProjectId();

    return firestoreGuard(() => fn(client, projectId));
  }

  /// Executes a Firestore v1 API operation with automatic projectId injection.
  Future<R> v1<R>(
    Future<R> Function(firestore_v1.Firestore api, String projectId) fn,
  ) => _run(
    (client, projectId) => fn(
      firestore_v1.Firestore(client: client, endPoint: firestoreApiHost),
      projectId,
    ),
  );

  /// Closes the HTTP client and releases resources.
  ///
  /// [Http2Client.close] rejects new requests immediately and drains the
  /// in-flight ones in the background, so pooled connections may outlive
  /// this call by as long as their last response takes to finish.
  ///
  /// Does nothing to a client that was never created, so closing an unused
  /// Firestore performs no credential lookup or network I/O.
  Future<void> close() => _closeFuture ??= _close();

  Future<void>? _closeFuture;

  Future<void> _close() async {
    final clientFuture = _clientFuture;
    try {
      if (clientFuture != null) (await clientFuture).close();
    } catch (_) {
      // Client creation failed, so there is no client to close.
    } finally {
      _transport?.close();
    }
  }
}
