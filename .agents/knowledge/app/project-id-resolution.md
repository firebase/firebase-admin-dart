---
type: Decision
title: One fixed project-ID resolution order
description: All services resolve the project ID in one fixed order through `FirebaseApp.resolveProjectIdSync()` and `getProjectId()`, with explicit configuration before ambient environment and async discovery last.
tags: [app, project-id, credentials]
agents_md: when-touching
governs:
  - packages/firebase_admin_sdk/lib/src/app/**
  - packages/firebase_admin_sdk/lib/src/*/*_http_client.dart
  - packages/firebase_admin_sdk/lib/src/firestore/**
  - packages/google_cloud_firestore/lib/src/firestore.dart
  - packages/google_cloud_firestore/lib/src/firestore_http_client.dart
  - packages/google_cloud_firestore/lib/src/*_reader.dart
  - packages/google_cloud_firestore/lib/src/write_batch.dart
  - packages/google_cloud_firestore/lib/src/collection_group.dart
  - packages/google_cloud_firestore/lib/src/reference/query.dart
  - packages/google_cloud_firestore/lib/src/reference/query_options.dart
  - packages/google_cloud_firestore/lib/src/reference/aggregate_query.dart
sources:
  - id: resolve-sync
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: Covers every source that can be read synchronously
    title: The `resolveProjectIdSync` dartdoc, with the order and Node's `getExplicitProjectId`
  - id: get-project-id
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: Future<String> getProjectId(
    title: The async resolver, which adds discovery
  - id: env-non-empty
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: if (value != null && value.isNotEmpty) return value;
    title: "`_projectIdFromEnvironment` skips empty variables"
  - id: stale-getter-doc
    resource: ../../../packages/firebase_admin_sdk/lib/src/app/firebase_app.dart
    symbol: ProjectIdProvider.discoverProjectId()
    title: The `projectId` getter's dartdoc, which names the removed `ProjectIdProvider`
  - id: admin-firestore-sync
    resource: ../../../packages/firebase_admin_sdk/lib/src/firestore/firestore.dart
    symbol: final projectId = app.resolveProjectIdSync();
    title: Admin Firestore passes only the synchronously known project ID
  - id: firestore-resolve
    resource: ../../../packages/google_cloud_firestore/lib/src/firestore_http_client.dart
    symbol: Future<String> resolveProjectId()
    title: Firestore's own resolver, which shares one async discovery
  - id: firestore-initialize
    resource: ../../../packages/google_cloud_firestore/lib/src/firestore.dart
    symbol: Future<void>? _initializeIfNeeded()
    title: Firestore resolves the project ID before building resource names
  - id: lazy-cursor
    resource: ../../../packages/google_cloud_firestore/lib/src/reference/query_options.dart
    symbol: List<firestore_v1.Value> encodeValues()
    title: Query cursors keep raw values and encode them when the request is built
  - id: node-create-cursor
    resource: https://github.com/googleapis/google-cloud-node/blob/main/handwritten/firestore/dev/src/reference/query.ts
    title: "Node's `Query.createCursor()`, which encodes cursor values when the query is built"
  - id: node-initialize
    resource: https://github.com/googleapis/google-cloud-node/blob/main/handwritten/firestore/dev/src/index.ts
    title: "Node's `Firestore.initializeIfNeeded()`"
---

# Where it lives

- Enforced by: nothing; review only.
- The order, how an injected environment replaces the process environment, and the sync/async split: the dartdoc of `resolveProjectIdSync` in `firebase_app.dart`.[^resolve-sync]
- Async discovery last: `getProjectId` in `firebase_app.dart`, through `package:google_cloud`.[^get-project-id]
- Empty variables are skipped: `_projectIdFromEnvironment` in `firebase_app.dart`.[^env-non-empty]

## Firestore

- Admin Firestore hands over only what `resolveProjectIdSync` finds, in `firestore.dart`.[^admin-firestore-sync]
- `google_cloud_firestore` discovers the rest itself: `resolveProjectId` in `firestore_http_client.dart`.[^firestore-resolve]
- Async entry points await `_initializeIfNeeded` in `firestore.dart` before building a resource name.[^firestore-initialize]
- Query cursors hold their raw values and run `encodeValues` only when the request is built, in `query_options.dart`.[^lazy-cursor]

# Decision

Every service resolves the project ID through `FirebaseApp.resolveProjectIdSync()` and `getProjectId()`. An explicit credential outranks the ambient environment.

Per-service discovery, such as an earlier `ProjectIdProvider`, was replaced by this shared resolver. The discovery sources themselves live upstream in `google_cloud`.

Firestore is the exception, because `google_cloud_firestore` never imports the admin SDK. It keeps its own resolver, and like Node's `initializeIfNeeded()`,[^node-initialize] it resolves the project ID asynchronously before the first request instead of requiring it up front. Resource names embed the project, so they are built only after that.

Query cursor values are the exception to Node parity. Node's `createCursor` encodes them when the query is built,[^node-create-cursor] so a `DocumentReference` cursor throws before the client is initialized. Dart keeps the raw values and encodes them with the request, so `startAt([doc])` works on a fresh instance. Cursor equality compares the values as they would encode, without needing the project ID.

**Trap:** the dartdoc of the `projectId` getter tells services to use `ProjectIdProvider.discoverProjectId()`, which doesn't exist.[^stale-getter-doc] Use the resolver.

# Why

For cursors, the likely reason (not recorded): building a query is synchronous, and on Cloud Run or Compute Engine without `GOOGLE_CLOUD_PROJECT` the project ID is known only after the first request, so eager encoding makes reference cursors unusable there.

The maintainers' stated reason: apps configured with a service account for one project, while running on Google Cloud infrastructure in another, must resolve the service account's project instead of the host project. The shared resolver lets every service resolve a configured service account's project without a hop to the gcloud CLI or the metadata server.

# Rules for agents

- **Must not:** let ambient environment variables override an explicit credential's project.
- **Must not:** do async discovery on a synchronous construction path.
- **Must not:** add per-service discovery logic outside `google_cloud_firestore`.
- **Must:** in `google_cloud_firestore`, write `if (firestore._initializeIfNeeded() case final pending?) await pending;` before building a resource name outside `_firestoreClient.v1`. It returns null when the project is known, so such a request is still built synchronously, and every new async entry point needs a case in `test/project_id_discovery_test.dart`. `Firestore.projectId` throws until the ID is known, so a sync path that reads it fails on a fresh instance that relies on the gcloud CLI or the metadata server.

- **Must not:** encode a query cursor value, or anything else that can hold a `DocumentReference`, while the query is being built. Validate eagerly, encode in `_toCursor` or a lazy pipeline value.

# Related

- [Environment reads go through a zone override first](/environment/zone-injected-environment.md)
- [Generic Google-auth features live upstream, not in this repo](/architecture/upstream-generic-auth-features.md)
- [Port of the Node.js Admin SDK](/architecture/node-port.md)

[^resolve-sync]: The `resolveProjectIdSync()` dartdoc
[^get-project-id]: `getProjectId()`
[^env-non-empty]: `_projectIdFromEnvironment`
[^stale-getter-doc]: The `projectId` getter's dartdoc
[^admin-firestore-sync]: Admin Firestore's settings mapping
[^firestore-resolve]: `FirestoreHttpClient.resolveProjectId()`
[^firestore-initialize]: `Firestore._initializeIfNeeded()`
[^node-initialize]: Node's `initializeIfNeeded()`
[^lazy-cursor]: `_QueryCursor.encodeValues()`
[^node-create-cursor]: Node's `Query.createCursor()`
