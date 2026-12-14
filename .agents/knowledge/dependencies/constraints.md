---
type: Constraint
title: "Dependency constraints: bounds, consumers and the SDK floor"
description: "Upper bounds are widened without raising minimums and lower bounds are untested, so they are raised only when the code needs it; `firebase_admin_sdk` must keep resolving for `firebase_functions` and, with `google_cloud_firestore`, in pub workspaces that contain a stable Flutter app, so Flutter-pinned packages such as `meta` keep low lower bounds; the `environment.sdk` floor is split between the workspace/`google_cloud_firestore` floor and `firebase_admin_sdk`'s lower floor, repeated as text in `CONTRIBUTING.md`, the admin README and the `lint` matrix."
tags: [dependencies, pubspec, versioning, flutter, downstream, dart-sdk, ci]
agents_md: always
governs:
  - packages/*/pubspec.yaml
  - pubspec.yaml
  - "**/pubspec.yaml"
  - .github/workflows/build.yml
sources:
  - id: admin-firestore-range
    resource: ../../../packages/firebase_admin_sdk/pubspec.yaml
    symbol: "google_cloud_firestore: '>="
    title: An explicit range in `firebase_admin_sdk`'s pubspec
  - id: firestore-cloud-range
    resource: ../../../packages/google_cloud_firestore/pubspec.yaml
    symbol: "google_cloud: '>="
    title: An explicit range in `google_cloud_firestore`'s pubspec
  - id: firestore-protobuf-caret
    resource: ../../../packages/google_cloud_firestore/pubspec.yaml
    symbol: "google_cloud_protobuf: ^"
    title: A caret constraint on a 0.x Google Cloud package in `google_cloud_firestore`'s pubspec
  - id: admin-meta
    resource: ../../../packages/firebase_admin_sdk/pubspec.yaml
    symbol: "meta:"
    title: "`firebase_admin_sdk`'s `meta` constraint"
  - id: firestore-meta
    resource: ../../../packages/google_cloud_firestore/pubspec.yaml
    symbol: "meta:"
    title: "`google_cloud_firestore`'s `meta` constraint"
  - id: root-pubspec
    resource: ../../../pubspec.yaml
    symbol: "environment:"
    title: The workspace root's SDK constraint
  - id: firestore-sdk
    resource: ../../../packages/google_cloud_firestore/pubspec.yaml
    symbol: "environment:"
    title: "`google_cloud_firestore`'s SDK constraint"
  - id: admin-pubspec
    resource: ../../../packages/firebase_admin_sdk/pubspec.yaml
    symbol: "environment:"
    title: "`firebase_admin_sdk`'s SDK constraint"
  - id: firestore-pubspec
    resource: ../../../packages/google_cloud_firestore/pubspec.yaml
    symbol: Spans the releases that run on the minimum
    title: "`google_cloud_firestore`'s `analyzer` range, chosen around the floor"
  - id: lint-job
    resource: ../../../.github/workflows/build.yml
    symbol: "name: Lint (Dart"
    title: The `lint` job, which analyzes on the workspace SDK floor, stable and dev
  - id: contributing-floor
    resource: ../../../CONTRIBUTING.md
    symbol: "**Dart SDK**"
    title: CONTRIBUTING's prerequisites, which state the workspace floor as text
  - id: readme-floor
    resource: ../../../packages/firebase_admin_sdk/README.md
    symbol: "**Dart SDK"
    title: The admin README, which states `firebase_admin_sdk`'s floor as text
---

# Where it lives

- Enforced by (constraint style): nothing; review only. No CI job runs `dart pub downgrade`, so lower bounds are untested.
- Enforced by (flutter workspaces and firebase_functions): nothing; review only. No CI job resolves the packages together with Flutter.
- Enforced by (minimum Dart SDK): the `lint` job, `name: Lint (Dart` in `.github/workflows/build.yml`, whose matrix analyzes `firebase_admin_sdk` on the workspace SDK floor.[^lint-job] Nothing runs the tests on it, and nothing in CI installs `firebase_admin_sdk`'s lower SDK floor directly (language-version rules in `dart analyze` still enforce it).
- Ranges widened across breaking releases: `'>=a <b'` constraints such as `google_cloud_firestore: '>=` in `packages/firebase_admin_sdk/pubspec.yaml`[^admin-firestore-range] and `google_cloud: '>=` in `packages/google_cloud_firestore/pubspec.yaml`.[^firestore-cloud-range]
- Caret constraints, the default, also on some 0.x Google Cloud packages: `google_cloud_protobuf: ^` in `packages/google_cloud_firestore/pubspec.yaml`.[^firestore-protobuf-caret]
- The `meta` lower bound held at what Flutter stable pins: `meta:` in `packages/firebase_admin_sdk/pubspec.yaml`[^admin-meta] and `packages/google_cloud_firestore/pubspec.yaml`.[^firestore-meta]
- The split SDK floors: `environment:` `sdk:` in the workspace root `pubspec.yaml`[^root-pubspec] and `packages/google_cloud_firestore/pubspec.yaml`[^firestore-sdk] carry the higher workspace/Firestore floor, while `packages/firebase_admin_sdk/pubspec.yaml`[^admin-pubspec] (and its examples) keep a lower floor.
- A dev-dependency range chosen around the floor: the `analyzer` comment, `Spans the releases that run on the minimum`, in `packages/google_cloud_firestore/pubspec.yaml`.[^firestore-pubspec]
- The floors as text: `**Dart SDK**` in `CONTRIBUTING.md`[^contributing-floor] and the `lint` matrix's first entry[^lint-job] repeat the workspace floor, while `**Dart SDK` in `packages/firebase_admin_sdk/README.md`[^readme-floor] repeats `firebase_admin_sdk`'s floor.

# Constraint

## Constraint style

- Upper bounds are widened without raising the minimums. A range can span two breaking lines at once, as `google_cloud` does. The `google_cloud_*` packages ship breaking 0.x minors often, and `googleapis` ships breaking majors.
- Lower bounds were tightened to versions known to work on the supported SDK.
- Lower bounds are untested. The analyze job on the SDK floor resolves older versions only where newer ones need a newer SDK, and CI analyzes only `firebase_admin_sdk` (see [lints and analysis](/ci/lint-and-format.md)).

## Flutter workspaces and firebase_functions

`firebase_admin_sdk` is a dependency of `firebase_functions` (firebase/firebase-functions-dart), and both published packages must resolve in a pub workspace that also contains a stable Flutter app.

- The Flutter SDK pins some packages to exact versions: `meta`, `collection` and, through `flutter_localizations`, `intl`. The regular `dependencies` of both packages must not raise their lower bounds above what Flutter stable ships. The `meta` lower bound was lowered for this reason.
- APIs that downstream SDKs need stay public or injectable, for example `UrlKeyFetcher`'s client (see [How tokens are verified](/auth/jwt-verification.md)).
- Dev dependencies aren't affected: consumers don't resolve them.

## Minimum Dart SDK

- The SDK floor is intentionally split: the workspace root `pubspec.yaml` and `google_cloud_firestore` carry a higher floor (`^3.13.3`, required by the `google_cloud_*` packages), while `firebase_admin_sdk` and its examples keep a lower floor (`^3.9.0`) via wide dependency ranges on `google_cloud_firestore` and `google_cloud_storage`.
- Code must analyze on the workspace floor, and run on the stable and beta SDKs. Tests run only on stable and beta.
- Library code in `firebase_admin_sdk` uses null-aware elements (`'tenant_id': ?tenantId`), which need Dart 3.8, so its floor can't drop below 3.8 without code changes.
- `CONTRIBUTING.md` and the `lint` matrix repeat the workspace floor as text, while `packages/firebase_admin_sdk/README.md` repeats `firebase_admin_sdk`'s floor, none reading from the pubspecs. A change to either floor updates its matching text entries.

# Why

## Constraint style

The maintainers' stated reasons:

- Minimum versions were tightened (with `dart pub upgrade --tighten`) to versions that work on the supported SDK.
- Upper bounds are widened without bumping minimum versions, so downstream applications can resolve the newer releases.

## Flutter workspaces and firebase_functions

- The maintainers' stated reason, recorded in both packages' CHANGELOGs: the `meta` constraint was lowered to allow workspaces with stable Flutter. The likely reason (not recorded) it matters here: `firebase_functions` depends on the admin package, so it must resolve in those workspaces too.
- The likely mechanism (not recorded): the Flutter SDK pins `meta` and friends to exact versions, so a dependency demanding a newer one makes the shared workspace unsolvable.
- The likely use case (not recorded): Dart Cloud Functions or shared model packages living in the same workspace as a Flutter app. Users do share models between Flutter and `google_cloud_firestore`.

## Minimum Dart SDK

- `google_cloud_firestore` (and therefore the workspace root and CI `lint` matrix, which bootstrap the whole workspace) requires the higher floor because its `google_cloud_*` dependencies require it and cannot span older minors across breaking protobuf renames.
- `firebase_admin_sdk` keeps its lower floor because its own code needs no newer SDK or APIs; widening its ranges on `google_cloud_firestore` and `google_cloud_storage` lets consumers on older Dart SDKs keep resolving compatible releases while newer SDKs resolve the latest versions automatically.
- Ask a maintainer before raising either floor. The likely reason `firebase_admin_sdk` can't go much lower (not recorded): pub workspaces need Dart 3.6, and null-aware elements need 3.8.

# Rules for agents

- **Must:** widen a range, and add a CHANGELOG line, rather than force users onto a new minor.
- **Must:** when widening `googleapis`, check that every generated API the package imports still exists in the new major. A generated client has left `googleapis` before: `firebaseremoteconfig` (see [unsupported services](/scope/unsupported-services.md)).
- **Must not:** raise a lower bound unless the code needs the newer version.
- **Must not:** rewrite existing caret constraints into ranges, or the reverse, just to match a pattern.
- **Must not:** raise the lower bound of `meta`, `collection` or `intl` (for example with `dart pub upgrade --tighten`) without checking the versions Flutter stable pins, and never above them.
- **Must not:** break APIs that `firebase_functions` uses without coordinating with that SDK.
- **Must:** when adding a dependency, check its newest version that still supports the SDK floor, as the `analyzer` range does.
- **Must not:** use language features or SDK APIs newer than the package's own SDK floor (for example, dot shorthands need Dart 3.10 and private named parameters need Dart 3.11, so they cannot be used in `firebase_admin_sdk` while it stays below those floors).
- **Must not:** raise either SDK floor — or align `firebase_admin_sdk` up to `google_cloud_firestore`'s floor — without maintainer agreement.

# Related

- [Storage is a thin wrapper over google_cloud_storage](/storage/google-cloud-storage-wrapper.md)
- [Releases, versioning, CHANGELOG and version.g.dart](/release/releases-and-versioning.md)
- [Small dependency set, no lockfiles or overrides](/dependencies/dependency-set.md)
- [Verifying ID tokens, session cookies and App Check tokens](/auth/jwt-verification.md)
- [Credential: sealed class, factories and discovery](/app/credentials.md)
- [Lints, analysis and formatting](/ci/lint-and-format.md)

[^admin-firestore-range]: `firebase_admin_sdk`'s pubspec
[^firestore-cloud-range]: `google_cloud_firestore`'s pubspec
[^firestore-protobuf-caret]: The `google_cloud_protobuf` caret in `google_cloud_firestore`'s pubspec
[^admin-meta]: `meta` in `firebase_admin_sdk`'s pubspec
[^firestore-meta]: `meta` in `google_cloud_firestore`'s pubspec
[^root-pubspec]: The workspace root's pubspec
[^firestore-sdk]: `google_cloud_firestore`'s pubspec
[^admin-pubspec]: `firebase_admin_sdk`'s pubspec
[^firestore-pubspec]: The `analyzer` comment in `google_cloud_firestore`'s pubspec
[^lint-job]: The `lint` job in `build.yml`
[^contributing-floor]: CONTRIBUTING's prerequisites
[^readme-floor]: The admin README's requirements
