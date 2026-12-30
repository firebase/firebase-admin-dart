## 0.6.2-wip

- `FirebaseApp.client` now sends `Accept-Encoding: gzip` on requests over HTTP/2 and inflates gzip response bodies transparently, as `dart:io`'s HTTP/1.1 client does. Before, API responses were downloaded uncompressed, and a service that asked for gzip itself received the raw compressed bytes.
- Fixed `MultiFactorInfo` parsing `enrolledAt` as epoch milliseconds. Identity Toolkit returns an RFC 3339 timestamp, so every enrolled factor was dropped from `UserRecord.multiFactor` and `enrolledFactors` was always empty.
- Identity Toolkit requests now retry on HTTP 503, like the Node.js SDK: up to 4 retries, after the `Retry-After` delay or after 0 s, 1 s, 2 s and 4 s. Before, a brief Identity Toolkit outage made calls such as `getUser` throw `auth/internal-error`.

## 0.6.1

- Widen `google_cloud_firestore` dependency constraint to `>=0.5.4 <0.8.0`.

## 0.6.0

- **Breaking:** Fixed `TenantAwareAuth` not scoping Identity Toolkit v1 user management, email link, and session cookie requests to `tenantId`. These calls now target the configured tenant rather than the default project, `TenantAwareAuth.importUsers` rejects records with a mismatching `tenantId`, and `TenantAwareAuth.verifyIdToken` / `verifySessionCookie` check the tenant claim before revocation lookups.
  - **Migration note:** Users created through `TenantAwareAuth` on `<= 0.5.6` were written to the default project and will not appear under `TenantAwareAuth` after upgrading. To move them to a tenant:
    - **List & filter:** Paginate through `auth.listUsers()` (max 1,000 per page) and filter to the affected users.
    - **Re-import:** Import them in batches of up to 1,000 with `tenantAuth.importUsers(...)`. To preserve passwords, ensure your service account can read password hashes (so `passwordHash`/`passwordSalt` are not redacted), pass `base64Decode(...)` for non-empty `passwordHash`/`passwordSalt` values, and pass `UserImportOptions` with `UserImportHashOptions(algorithm: HashAlgorithmType.scrypt, ...)` using `base64Decode`-d `key` (`base64_signer_key`), `saltSeparator` (`base64_salt_separator`), `rounds`, and `memoryCost` (`mem_cost`) from **Firebase Console > Authentication > Users > `⋮` > Password hash parameters** (pass `null` for `parallelization`, `blockSize`, and `derivedKeyLength`; `utf8.encode` will silently double-encode hashes).
    - **Delete originals:** Remove default-project copies with `auth.deleteUsers(...)` (max 1,000 per call, 1 QPS) only for records whose batch `index` is not listed in `UserImportResult.errors`.
- **Breaking:** `sendEachForMulticast` now accepts `MulticastMessagePayload`; implementers of `Messaging` must update overrides to use the wider parameter type. Add `FidMulticastMessage` for sending to multiple Firebase Installation IDs, and allow mixed token and FID targets in `MulticastMessage`. Deprecate `MulticastMessage` and its `tokens` field in favor of FIDs. (thanks to @jt274)
- Added Remote Config through `app.remoteConfig()`: read, validate, publish and roll back templates, list versions, and fetch a server template and evaluate it in process with `ServerTemplate.evaluate`.
- Require `http2: ^3.2.0`, whose `Http2Client` uses 4 MiB stream and 16 MiB connection receive windows instead of 64 KiB, so concurrent requests over the pooled `FirebaseApp.client` connection are no longer throttled to 64 KiB per round trip.
- Add FidMessage to support sending messages via Firebase Installation ID (FID). (thanks to @jt274)
- Require `googleapis: '>=17.0.0 <20.0.0'`. Version 17.0.0 adds the FCM `fid` field, and 18.0.0 and 19.0.0 are now supported.
- Fixed `updateUser` deleting the user's display name, photo URL and phone number whenever the `UpdateRequest` left them out, for example `UpdateRequest(disabled: true)`. Fields you leave out are now unchanged, and setting one to `null` still deletes it.
- Fixed linking a provider with `UpdateRequest.providerToLink`. Federated providers such as `google.com` were rejected as invalid, and the `email` and `phone` providers threw. `UpdateRequest.copyWith` no longer throws a `TypeError`.
- Validate tenant and SAML/OIDC provider IDs as safe URL path segments, rejecting malformed or path-traversal values with `auth/invalid-tenant-id` or `auth/invalid-provider-id`.
- Fixed `FirebaseApp.close()` leaving the app half closed when a service fails to close. The app is now always marked deleted and its HTTP client closed, and the error is rethrown afterwards.
- Migrate FCM topic management (`subscribeToTopic`, `unsubscribeFromTopic`) to FCM v1 REST API, and deprecate legacy IID methods (`subscribeToTopicLegacy`, `unsubscribeFromTopicLegacy`).
- Use pooled HTTP/2 connections by default via `package:http2`'s `Http2Client` for `FirebaseApp.client`, multiplexing concurrent HTTPS requests over persistent connections while keeping plain HTTP endpoints (such as GCE metadata server) on HTTP/1.1 fallback.

## 0.5.6

- Widen dependency upper bounds for `googleapis` (`>=16.0.0 <18.0.0`), `google_cloud_firestore` (`>=0.5.4 <0.7.0`), and `google_cloud_storage` (`>=0.6.0 <0.8.0`).

## 0.5.5

- Ensure usage tracking headers (`X-Firebase-Client`, `X-Goog-Api-Client`) are appended to outgoing requests without overwriting existing client library headers or duplicating runtime tokens.
- Fixed `app.storage()` ignoring `AppOptions.credential` and authenticating with
  Application Default Credentials instead. Storage now uses the app's
  authenticated client and project ID, like `Firestore` and `FirebaseApp.client`.
- Fixed `app.storage()` starting a credential lookup on construction, which could
  fail as an unhandled exception even when no storage operation was performed.
  The underlying client is now created on first use.
- Project ID resolution now consults the `AppOptions.credential` service account
  before the ambient environment, the gcloud CLI and the GCE metadata server, and
  ignores empty project ID environment variables. Apps configured with a service
  account for one project while running on Google Cloud infrastructure in another
  now resolve the service account's project instead of the host project. This
  also applies to `Firestore`, which previously used `AppOptions.projectId` alone
  and threw `StateError` when only a credential was configured.
- Require `google_cloud_firestore: ^0.5.4`.

## 0.5.4

- Fixed double-close errors when calling `Storage.delete()` prior to `FirebaseApp.close()`.
- Fixed `Firestore` requests not carrying the SDK's usage-tracking headers
  (`X-Firebase-Client`, `X-Goog-Api-Client`).
- Update dependency `googleapis_auth: ^2.3.3` to fix `auth/insufficient-permission`
  errors with Application Default Credentials that have no quota project set.

## 0.5.3

- Require `google_cloud: '>=0.4.0 <0.6.0'`

## 0.5.2

- Remove dependency on `package:equatable`.
- Make `Query`, `CollectionReference`, `DocumentReference`, and `CollectionGroup` mockable.
- `Credential.createClient(List<String> scopes)` — create an authenticated `AuthClient` directly
  from a credential with custom scopes, without needing a `FirebaseApp` instance.
- AppOptions.additionalScopes` — append extra OAuth2 scopes to the SDK-managed HTTP client 
  without providing your own `AuthClient`.
- `FirebaseApp.client` is now part of the public API.
- Add support for custom claims in ID tokens.

## 0.5.1

- Reformatted CHANGELOG.md.
- Update dependency `meta: ^1.17.0` to allow workspaces with stable Flutter.
- Removed dependency on `package:googleapis_beta`.

## 0.5.0

- New release with a new name. See below for historical context.

> [!NOTE]
> Before 0.5.0, this package was published as
> [`package:dart_firebase_admin`](https://pub.dev/packages/dart_firebase_admin/versions/0.4.1)

> [!NOTE]
> Versions 0.0.1 to 0.0.6 were unrelated to this package and were released
> by [OttomanDeveloper](https://github.com/OttomanDeveloper/).

## 0.0.6 - 2024-04-07

- Updated dependencies

## 0.0.5

- Updated dependencies

## 0.0.4

- Updated dependencies

## 0.0.3

- Dart 3 Support Added
- Updated dependencies

## 0.0.2

- Updated dependencies

## 0.0.1

- admin sdk for firebase realtime database
- admin sdk for firebase authentication
- now you can load your service file as map [Just copy the data inside service-account.json file]
