---
type: Decision
title: One fixed project-ID resolution order
description: All services resolve the project ID in one fixed order through `FirebaseApp.resolveProjectIdSync()` and `getProjectId()`, with explicit configuration before ambient environment and async discovery last, and only the discovered result cached per app.
tags: [app, project-id, credentials]
agents_md: when-touching
governs:
  - packages/firebase_admin_sdk/lib/src/app/**
  - packages/firebase_admin_sdk/lib/src/*/*_http_client.dart
sources:
  - id: resolve-sync
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: Covers every source that can be read synchronously
    title: The `resolveProjectIdSync` dartdoc, with the order and Node's `getExplicitProjectId`
  - id: get-project-id
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: Future<String> getProjectId(
    title: The async resolver, which adds discovery
  - id: discovery-cache
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: final pending = _pendingProjectId ??= Future.sync(_computeProjectId)
    title: The per-app cache and shared in-flight discovery in `getProjectId`
  - id: discovery-seam
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: FirebaseApp.withProjectIdDiscovery({
    title: The internal constructor that replaces async discovery in tests
  - id: node-messaging-cache
    resource: https://github.com/firebase/firebase-admin-node/blob/main/src/messaging/messaging.ts
    title: Node caches the project ID per service; google-auth-library caches it in `GoogleAuth`
  - id: env-non-empty
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: if (value != null && value.isNotEmpty) return value;
    title: "`_projectIdFromEnvironment` skips empty variables"
  - id: stale-getter-doc
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: ProjectIdProvider.discoverProjectId()
    title: The `projectId` getter's dartdoc, which names the removed `ProjectIdProvider`
---

# Where it lives

- Enforced by: nothing; review only.
- The order, how an injected environment replaces the process environment, and the sync/async split: the dartdoc of `resolveProjectIdSync` in `firebase_app.dart`.[^resolve-sync]
- Async discovery last: `getProjectId` in `firebase_app.dart`, through `package:google_cloud`.[^get-project-id]
- The discovered project ID is cached per app, with one shared in-flight lookup and no caching of failures: `getProjectId` in `firebase_app.dart`.[^discovery-cache] The shared lookup carries a failure as a value, so callers in other error zones get the error instead of hanging. Tests replace discovery through the `@internal` `FirebaseApp.withProjectIdDiscovery` constructor.[^discovery-seam]
- Empty variables are skipped: `_projectIdFromEnvironment` in `firebase_app.dart`.[^env-non-empty]

# Decision

Every service resolves the project ID through `FirebaseApp.resolveProjectIdSync()` and `getProjectId()`. An explicit credential outranks the ambient environment.

Only the async discovery result is cached, once per `FirebaseApp`. The sync sources are read on every call, because tests inject the environment per zone and through the `environment` parameter; a call that passes `environment` bypasses the cache. A failed discovery is not cached, so the next call retries. This matches `FirestoreHttpClient.resolveProjectId()` in `google_cloud_firestore`. Node also caches the project ID (in each service, in `ApplicationDefaultCredential` and in google-auth-library's `GoogleAuth`),[^node-messaging-cache] but Dart deliberately never caches a failed lookup.

Per-service discovery, such as an earlier `ProjectIdProvider`, was replaced by this shared resolver. The discovery sources themselves live upstream in `google_cloud`.

**Trap:** the dartdoc of the `projectId` getter tells services to use `ProjectIdProvider.discoverProjectId()`, which doesn't exist.[^stale-getter-doc] Use the resolver.

# Why

Without the cache, every admin request and token verification re-ran discovery. `package:google_cloud` caches only the metadata-server result, so with `gcloud config set project` each call spawned `gcloud`, costing roughly 0.5 to 2 s in local development.

The maintainers' stated reason: apps configured with a service account for one project, while running on Google Cloud infrastructure in another, must resolve the service account's project instead of the host project. The shared resolver lets every service resolve a configured service account's project without a hop to the gcloud CLI or the metadata server.

# Rules for agents

- **Must not:** let ambient environment variables override an explicit credential's project.
- **Must not:** do async discovery on a synchronous construction path.
- **Must not:** add per-service discovery logic.
- **Must not:** cache the synchronous sources or a failed discovery, or start a discovery for a deleted app.
- **Must not:** let the shared lookup complete with an error; an error can't cross error zones, so other callers would hang.
- **Must:** replace discovery in tests with `FirebaseApp.withProjectIdDiscovery`, never by shelling out to `gcloud`.

# Related

- [Environment reads go through a zone override first](/environment/zone-injected-environment.md)
- [Generic Google-auth features live upstream, not in this repo](/architecture/upstream-generic-auth-features.md)
- [Port of the Node.js Admin SDK](/architecture/node-port.md)

[^resolve-sync]: The `resolveProjectIdSync()` dartdoc
[^get-project-id]: `getProjectId()`
[^discovery-cache]: `getProjectId()`'s cache
[^discovery-seam]: `FirebaseApp.withProjectIdDiscovery`
[^node-messaging-cache]: firebase-admin-node `Messaging.projectId` in `messaging.ts`
[^env-non-empty]: `_projectIdFromEnvironment`
[^stale-getter-doc]: The `projectId` getter's dartdoc
