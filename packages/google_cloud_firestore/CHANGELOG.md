## Unreleased

- Enforced a 10 MiB UTF-8 REST/JSON payload byte budget per `BulkWriter` batch (on both initial and retried batches) while still sending any single write larger than 10 MiB solo, and avoided per-byte traversal when validating or inspecting `Uint8List` fields (also allowing `Uint8List` inside `FieldValue.arrayUnion()` and `FieldValue.arrayRemove()`).
- Fixed `BulkWriter` reliability issues: writes are now validated and prepared once up front (so `toFirestore()` runs once and invalid input throws synchronously without flushing earlier batches or hanging `close()`), retried writes no longer leak pending-operation capacity or hang a waiting `flush()`/`close()`, retry batch sizes stay clamped when combined with small max batch sizes or pre-add splits, `RESOURCE_EXHAUSTED` is retried by default with max backoff clamped at 60 seconds, and zero-millisecond rate-limit waits no longer drop batches.

## 0.7.0

- **Breaking:** Require Dart `^3.13.3` and update `google_cloud_firestore_v1` to `^0.6.0`, `google_cloud_protobuf` to `^0.6.0`, `google_cloud_rpc` to `^0.7.0`, and `google_cloud_type` to `^0.6.0` (migrating internal protobuf types to their `Wkt*` names).
- Fixed `Firestore` throwing `StateError: Project ID has not been discovered yet` when the project ID could only be found through the gcloud CLI or the metadata server, for example on Cloud Run or Compute Engine without `GOOGLE_CLOUD_PROJECT`. `DocumentReference.get()`, `create()`, `set()`, `update()` and `delete()`, `getAll()`, `WriteBatch.commit()`, `runTransaction()`, `Query.get()`, `AggregateQuery.get()` and `explain()`, and `getPartitions()` now discover the project ID before building their requests, like the Node Admin SDK, so no explicit `Settings.projectId` is needed. Concurrent first requests share one lookup. `Pipeline.createFrom()` no longer throws for a query that filters on a `DocumentReference` before the project ID is known.
- When no project ID can be found, these calls now fail with the `MetadataServerException` from `package:google_cloud`'s discovery, which lists the environment variables to set, instead of a `StateError`. Code that caught `StateError` for a missing project ID should catch `MetadataServerException` too.

## 0.6.0

- Fixed a failed first read in `runTransaction()` also being reported to the zone as an uncaught async error, once per attempt, alongside the error the caller receives. A transient error that the transaction recovered from on retry could still crash an isolate that treats uncaught errors as fatal. Applies to `get`, `getAll`, `getQuery`, `getAggregateQuery` and `executePipeline` in read-write and read-only transactions.
- Fixed `Transaction.getAll()` with an empty list failing a read-write transaction with `aborted: Transaction max attempts exceeded` after retrying. It now throws an `ArgumentError` straight away, like `Firestore.getAll()` and the Node Admin SDK.
- Spread more than 10 concurrent requests over multiple HTTP/2 connections: each connection now carries up to 10 streams instead of 100, and up to 10 idle connections stay open between bursts. This speeds up large parallel reads, which previously shared one connection. Nothing changes at 10 or fewer concurrent requests.
- Fixed `sum` and `average` aggregations and `findNearest()` vector queries built from a `limitToLast()` query running over the first documents instead of the last. They now send the same flipped ordering and cursors as `Query.get()`, and vector query results are returned in the query's order, matching the Node Admin SDK. Like `Query.get()`, they now throw an `ArgumentError` when the `limitToLast()` query has no `orderBy()` clause instead of silently running the wrong query.
- Fixed `limitToLast()` queries returning documents in reverse order from `Query.get()`, `Query.explain()` and `Transaction.getQuery()`. Results and `docChanges` now follow the query's `orderBy`, matching the Node Admin SDK.
- Fixed Firestore requests running about 2× slower under concurrent load since 0.5.5. `package:http2` advertised only a 64 KiB receive window, which every request on a pooled HTTP/2 connection shared; `http2` 3.2.0 raises it to 4 MiB per stream and 16 MiB per connection. Requires `http2: ^3.2.0`.
- Fixed `Firestore.terminate()` creating the auth client of a Firestore that never sent a request just to close it. Without Application Default Credentials this threw `MetadataServerException`, and a failed credential lookup left the HTTP/2 transport open. Requests made after `terminate()` now throw a `StateError` (an `Error`, not an `Exception`) instead of opening a new client.
- Added `CollectionReference.listDocumentsPages()`, which lists a collection's documents, including missing documents, one `DocumentReferencePage` at a time. It takes an optional `pageSize` and a `pageToken` to resume from a previous page's `nextPageToken`, so large collections can be walked without holding every reference in memory.
- Fixed `CollectionReference.listDocuments()` returning only the first page of results. It now follows `nextPageToken` until the collection is exhausted, matching the Node Admin SDK, so large collections and missing documents past the first page are no longer silently dropped.
- Fixed `DocumentReference.listCollections()` and `Firestore.listCollections()` returning only the first page of collection IDs. They now follow `nextPageToken` until every collection has been returned.
- **Breaking:** `PipelineFunctions.join` and `PipelineFunctions.split` now require their delimiter, matching `PipelineExpression` and the Node Admin SDK. A one-argument call was always rejected by the backend with `INVALID_ARGUMENT`.
- **Breaking:** `PipelineFunctions.mapRemove` and `PipelineExpression.mapRemove` take a single key (a `String` or an expression) and send `map_remove(map, key)`, like the Node Admin SDK, instead of an `Iterable` of keys. Chain `.mapRemove('a').mapRemove('b')` to remove several keys.
- **Breaking:** `PipelineResult.get` now resolves dot-separated paths such as `'metadata.lang'` as nested fields, like `DocumentSnapshot.get`, and also accepts a `FieldPath`. A top-level field whose name contains a dot, which `get('a.b')` used to return, is now read with `get(FieldPath(['a.b']))`. A string that is empty, starts or ends with `.`, or contains `..` or any of `*~/[]` now throws an `ArgumentError` instead of returning `null`.
- **Breaking:** `PipelineFunctions.arrayTransform` no longer takes a trailing index alias. Use the new `PipelineFunctions.arrayTransformWithIndex(array, elementAlias, indexAlias, transform)`, which matches `PipelineExpression.arrayTransformWithIndex` and the Node Admin SDK and sends the same `array_transform` function.
- Fixed `PipelineFunctions.arrayMaximum`, `arrayMaximumN`, `arrayMinimum`, `arrayMinimumN` and `arraySum` sending function names (`array_maximum`, ...) that the backend rejects. They now send `maximum`, `maximum_n`, `minimum`, `minimum_n` and `sum`, like their `PipelineExpression` counterparts.
- Fixed `Pipeline.addFields` sending one `alias` function per field instead of a single map keyed by alias, which the backend rejected.
- Fixed `PipelineSource.collectionGroup()`, and `createFrom()` on a collection group query, omitting the leading root ancestor argument of the `collection_group` stage.
- Fixed `PipelineValueType.double` sending `'double'` instead of `'float64'`, which made `isType` fail. Added the `int32`, `decimal128`, `maxKey`, `minKey`, `objectId` and `regex` value types.
- Fixed `cosineDistance`, `dotProduct`, `euclideanDistance` and `Pipeline.findNearest` sending a plain list of numbers as an array instead of a vector.
- Fixed Pipeline functions such as `equalAny`, `notEqualAny`, `arrayContainsAll`, `arrayContainsAny` and `mapMerge` failing when a `List` or `Map` argument holds expressions. Collection arguments are now sent as `array(...)` / `map(...)` functions, like the Node Admin SDK, and the static and fluent forms encode identically.
- Fixed the top-level `ascending()` and `descending()` sorting by a string constant when given a field name. A `String` now names a field, like everywhere else in the Pipeline API and in the Node Admin SDK.
- `Pipeline.select`, `addFields`, `aggregate` and `distinct` now throw an `ArgumentError` on a duplicate field name or alias instead of silently keeping the last one, like the Node Admin SDK.
- `PipelineExpression.substring` and `substringLiteral` now take `(position, [length])` like `PipelineFunctions.substring`: the second argument is a length, not an end index, and can be omitted.
- `PipelineExpression.round` now accepts the optional `decimalPlaces` argument.
- Exported the top-level `variable()` Pipeline helper.
- Every Pipeline function now has a single implementation shared by all of its forms. The fluent `PipelineExpression` method, the top-level helper (`equal`, `and`, `not`, ...) and the `Expression` alias forward to the `PipelineFunctions` function (and `field`, `constant` and `variable` to `Expression`), so every form sends the same request.
- `PipelineFunctions.arraySlice` now takes an optional `length`, like `PipelineExpression.arraySlice` and the Node Admin SDK.
- `PipelineFunctions.raw` now accepts `options`, like `Expression.raw`.
- `PipelineExpression.arrayContainsAll` and `arrayContainsAny` now also accept an array expression, like their `PipelineFunctions` forms and the Node Admin SDK.
- Fixed Pipeline field names that are not simple identifiers being sent unquoted. They are now backtick-quoted like the Node Admin SDK, so `field('first-name')` sends `` `first-name` ``. `field()` and `Expression.field()` also accept a `FieldPath`. `PipelineField.path` returns the quoted path, and `field('')` and `field('a..b')` now throw.
- Fixed `Pipeline.select`, `distinct` and the `groups` of `aggregate` keying a `String` field name that is not an identifier, such as `'last name'`, by the raw string, which the backend rejects as an invalid property path. It is now keyed by its quoted path, `` `last name` ``, like a `PipelineField`, so `select(['x-y', field('x-y')])` now throws for a duplicate key. An alias is still keyed as written, and must be a valid field path.
- Pipeline stages and functions now accept a `FieldPath` wherever they accept a `String` field name, as `field()` does: the target of every `PipelineFunctions` function, `ascending()` and `descending()`, the entries of `select`, `distinct`, `aggregate` groups and `removeFields`, `unnest`, `replaceWith`, and `findNearest`'s `vectorField` and `distanceResultField`. A `FieldPath` there used to be sent as a constant, which failed to encode.
- Fixed field paths containing a backtick being escaped as a lone backslash, which named a different field, in queries, field masks and Pipelines.
- Fixed `Pipeline.createFrom()` and `DocumentSnapshot` query cursors leaving `!=` and `not-in` fields out of the implicit ordering, and ordering inequality fields by their quoted names instead of segment by segment, unlike the backend and the Node Admin SDK. A snapshot cursor now needs a value for every inequality field.
- Fixed `Pipeline.createFrom()` of a query with a cursor on a descending ordering keeping the wrong side of the bound.
- Fixed `Pipeline.createFrom()` of a `VectorQuery` sending its `distanceThreshold` as an undocumented `find_nearest` option. It is now applied as a filter on the distance.
- Fixed `indexMode` being sent as an `index_mode` option the backend rejects; it is deprecated. `Pipeline.execute()` and `Transaction.executePipeline()` now ignore `indexMode`, and `PipelineIndexMode` is deprecated too: its only value, `recommended`, is already the backend's default.
- Fixed `Pipeline.findNearest(distanceThreshold:)` sending a `distance_threshold` option, which the backend rejects. It now adds a `where` stage after `find_nearest` that keeps the results within the threshold, as `Pipeline.createFrom()` does for a `VectorQuery`.
- Fixed Pipeline results failing to decode when a reference that names no document, such as the database root returned by `parent()`, is nested in a map or array. It now decodes to its resource name at every depth, as it already did for top-level fields.
- Pipeline raw options now match the Node Admin SDK. Every stage and source takes an optional `rawOptions`. Keys in `rawOptions` and `rawStage(options:)` are dot-separated paths merged into the typed options, and keys with an empty segment throw an `ArgumentError`. `rawStage` sends collections nested in a `Map` argument as `map(...)` / `array(...)` functions.
- `PipelineFunctions.add` and `multiply` take an optional trailing list of further operands, and `PipelineExpression.add` and `multiply` take `(second, [others])`, like the variadic Node Admin SDK functions. Further operands are sent as nested two-operand calls, `add(add(a, b), c)`, since the backend's `add` and `multiply` take exactly two operands.
- `PipelineSource.documents()` also accepts document paths such as `'books/book1'`, validated like `Firestore.doc()`.
- `PipelineFunctions.map()` also accepts a Dart `Map`, as in `map({'title': field('title')})`.
- Added the `PipelineOrdering.expr` and `PipelineOrdering.direction` getters.

## 0.5.5

- Fixed slow and failing requests under high concurrency by pooling shared HTTP/2 connections by default instead of opening a new HTTP/1.1 connection per request, via `package:http2`'s `Http2Client`. Credential endpoints that speak plain HTTP, such as the GCE/Cloud Run metadata server, keep using HTTP/1.1.
- Widen dependency upper bounds for `google_cloud_firestore_v1` (`>=0.5.2 <0.7.0`) and `google_cloud_rpc` (`>=0.5.2 <0.7.0`).
- Update `handleFirestoreException` to inspect `ServiceException.status` and `ServiceException.message` for compatibility with `google_cloud_rpc 0.6.0`.

## 0.5.4

- Added support for Firestore Pipelines: `Firestore.pipeline()`, the `Pipeline` stage builders, the `PipelineFunctions` expression catalog, and the top-level `equal`, `notEqual`, `lessThan`, `lessThanOrEqual`, `greaterThan`, `greaterThanOrEqual`, `and`, `or`, `not`, `field`, `constant`, `ascending` and `descending` helpers. The expression surface mirrors the Node Admin SDK.
- Added `PipelineSource.createFrom()` to convert a `Query` or `VectorQuery` into an equivalent Pipeline.
- Added `Transaction.executePipeline()` to run a Pipeline at a transaction's snapshot, with the same `indexMode`, `explain` and `rawOptions` parameters as `Pipeline.execute()`.
- Added Pipeline execution options on `Pipeline.execute()`: `indexMode`, `explain` for planner statistics (read back from `PipelineSnapshot.explainStats`), and a `rawOptions` escape hatch for options this SDK does not wrap yet.
- `PipelineFunctions.minimum()`/`maximum()` are aggregate-only; use `logicalMinimum()`/`logicalMaximum()` for the element-wise form.
- Fixed `Settings.ssl` being ignored when connecting to a custom `Settings.host` endpoint without `FIRESTORE_EMULATOR_HOST`.
- Fixed `FirestoreHttpClient.getProjectId()` and `_run()` ignoring `Settings.projectId` and `Settings.credential` service account project IDs when `GOOGLE_CLOUD_PROJECT` is set in the ambient process environment.

## 0.5.3

- Added `Settings.headers` to attach custom HTTP headers to every outgoing Firestore request.
- Fixed intermittent `ClientException: Connection closed before full header was received` on queries and aggregations under high concurrency; these now retry with backoff.
- Fixed `Firestore.getAll()` retrying transient errors indefinitely; it now retries a bounded number of times before surfacing the error.
- Updated `Transaction.delete` and `Transaction.update` type constraints to accept `DocumentReference<Object?>`. (thanks to @Levin-Me)
- Made `Timestamp` encodable by adding `toJson` method. (thanks to @OutdatedGuy)
- Update dependency `googleapis_auth: ^2.3.3` to fix `auth/insufficient-permission` errors with Application Default Credentials that have no quota project set.

## 0.5.2

- Fixed `Firestore.projectId` not reading `GOOGLE_CLOUD_PROJECT` when using Application Default Credentials locally.
- Fixed `FieldMask` not available from export. (thanks to @OutdatedGuy)
- Require `google_cloud: '>=0.4.0 <0.6.0'`

## 0.5.1

- Added retry support for `WriteBatch.commit()` on transient errors (`ABORTED`, `UNAVAILABLE`, `RESOURCE_EXHAUSTED`).
- Added an example.
- Added a more detailed project description.
- Update dependency `meta: ^1.17.0` to allow workspaces with stable Flutter.

## 0.5.0

- First release.
