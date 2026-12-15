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

part of '../firestore.dart';

/// A query bound set by `startAt`, `startAfter`, `endAt` or `endBefore`.
///
/// Holds the values as given, so a [DocumentReference] is encoded only when
/// the request is built, once the project ID is known. A value may also be an
/// already-encoded [firestore_v1.Value], as for [QueryPartition] cursors.
@immutable
class _QueryCursor {
  const _QueryCursor({
    required this.before,
    required this.values,
    required this.serializer,
  });

  final bool before;
  final List<Object?> values;

  /// Encodes [values], and compares them in [==] as they would encode.
  final Serializer serializer;

  /// The values as sent to the backend. Needs the project ID for references.
  List<firestore_v1.Value> encodeValues() => [
    for (final value in values) _encodeCursorValue(value, serializer),
  ];

  @override
  bool operator ==(Object other) {
    return other is _QueryCursor &&
        runtimeType == other.runtimeType &&
        before == other.before &&
        values.length == other.values.length &&
        values.indexed.every(
          (entry) =>
              _cursorValueEqual(entry.$2, other.values[entry.$1], serializer),
        );
  }

  @override
  int get hashCode =>
      Object.hash(before, Object.hashAll(values.map(_cursorValueHash)));
}

/// A deep, unmodifiable copy of the lists, maps and bytes in a validated
/// cursor [value], so that later changes by the caller don't reach the query.
///
/// Throws an [ArgumentError] for a map key that is not a [String], which the
/// encoder would reject when the query runs.
Object? _copyCursorValue(Object? value) {
  return switch (value) {
    Uint8List() => Uint8List.fromList(value),
    List() => List<Object?>.unmodifiable(value.map(_copyCursorValue)),
    Map() => Map<String, Object?>.unmodifiable({
      for (final MapEntry(:key, :value) in value.entries)
        (key is String
            ? key
            : throw ArgumentError.value(
                key,
                'key',
                'Cursor map keys must be strings.',
              )): _copyCursorValue(
          value,
        ),
    }),
    _ => value,
  };
}

firestore_v1.Value _encodeCursorValue(Object? value, Serializer serializer) {
  return value is firestore_v1.Value ? value : serializer.encodeValue(value)!;
}

/// Whether [value] can be encoded now: every [DocumentReference] in it belongs
/// to a [Firestore] whose project ID is known.
bool _canEncodeCursorValue(Object? value) {
  return switch (value) {
    DocumentReference() => value.firestore._knownProjectId != null,
    Uint8List() => true,
    List() => value.every(_canEncodeCursorValue),
    Map() => value.values.every(_canEncodeCursorValue),
    _ => true,
  };
}

/// Whether two cursor values encode to the same [firestore_v1.Value].
///
/// Never throws: before the project ID is known, a reference equals only a
/// reference to the same path from the same [Firestore], and nothing else.
bool _cursorValueEqual(Object? a, Object? b, Serializer serializer) {
  switch ((a, b)) {
    case (final List<Object?> a, final List<Object?> b)
        when a is! Uint8List && b is! Uint8List:
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_cursorValueEqual(a[i], b[i], serializer)) return false;
      }
      return true;
    case (final Map<Object?, Object?> a, final Map<Object?, Object?> b):
      if (a.length != b.length) return false;
      for (final MapEntry(:key, :value) in a.entries) {
        if (!b.containsKey(key)) return false;
        if (!_cursorValueEqual(value, b[key], serializer)) return false;
      }
      return true;
    case (
          final DocumentReference<Object?> a,
          final DocumentReference<Object?> b,
        )
        when !_canEncodeCursorValue(a) || !_canEncodeCursorValue(b):
      return identical(a.firestore, b.firestore) && a._path == b._path;
  }
  if (!_canEncodeCursorValue(a) || !_canEncodeCursorValue(b)) return false;
  return _valueEqual(
    _encodeCursorValue(a, serializer),
    _encodeCursorValue(b, serializer),
  );
}

/// A hash consistent with [_cursorValueEqual], for raw and encoded values.
///
/// Covers the common scalars and document IDs; other values hash alike.
int _cursorValueHash(Object? value) {
  return switch (value) {
    String() || bool() || int() => value.hashCode,
    BigInt() => value.toInt().hashCode,
    DocumentReference() => value.id.hashCode,
    firestore_v1.Value(:final stringValue?) => stringValue.hashCode,
    firestore_v1.Value(:final booleanValue?) => booleanValue.hashCode,
    firestore_v1.Value(:final integerValue?) => integerValue.hashCode,
    firestore_v1.Value(:final referenceValue?) =>
      referenceValue.split('/').last.hashCode,
    _ => 0,
  };
}

@immutable
class _QueryOptions<T> {
  const _QueryOptions({
    required this.parentPath,
    required this.collectionId,
    required this.converter,
    required this.allDescendants,
    required this.filters,
    required this.fieldOrders,
    this.startAt,
    this.endAt,
    this.limit,
    this.projection,
    this.limitType,
    this.offset,
    this.kindless = false,
    this.requireConsistency = true,
  });

  /// Returns query options for a single-collection query.
  /// Returns query options for a single-collection query.
  factory _QueryOptions.forCollectionQuery(
    _ResourcePath collectionRef,
    _FirestoreDataConverter<T> converter,
  ) {
    return _QueryOptions<T>(
      parentPath: collectionRef.parent()!,
      collectionId: collectionRef.id!,
      converter: converter,
      allDescendants: false,
      filters: const [],
      fieldOrders: const [],
    );
  }

  /// Returns query options for a collection group query.
  factory _QueryOptions.forCollectionGroupQuery(
    String collectionId,
    _FirestoreDataConverter<T> converter,
  ) {
    return _QueryOptions(
      parentPath: _ResourcePath.empty,
      collectionId: collectionId,
      converter: converter,
      allDescendants: true,
      filters: const [],
      fieldOrders: const [],
    );
  }

  /// Returns query options for querying all descendants of the specified reference.
  /// Used by recursiveDelete.
  /// @private
  /// @internal
  factory _QueryOptions.forKindlessAllDescendants(
    _ResourcePath parentPath,
    String collectionId, {
    required bool requireConsistency,
  }) {
    return _QueryOptions(
      parentPath: parentPath,
      collectionId: collectionId,
      converter: _jsonConverter as _FirestoreDataConverter<T>,
      allDescendants: true,
      filters: const [],
      fieldOrders: const [],
      kindless: true,
      requireConsistency: requireConsistency,
    );
  }

  final _ResourcePath parentPath;
  final String collectionId;
  final _FirestoreDataConverter<T> converter;
  final bool allDescendants;
  final List<_FilterInternal> filters;
  final List<_FieldOrder> fieldOrders;
  final _QueryCursor? startAt;
  final _QueryCursor? endAt;
  final int? limit;
  final firestore_v1.StructuredQuery_Projection? projection;
  final LimitType? limitType;
  final int? offset;
  final bool kindless;
  final bool requireConsistency;

  bool get hasFieldOrders => fieldOrders.isNotEmpty;

  _QueryOptions<U> withConverter<U>(_FirestoreDataConverter<U> converter) {
    return _QueryOptions<U>(
      converter: converter,
      parentPath: parentPath,
      collectionId: collectionId,
      allDescendants: allDescendants,
      filters: filters,
      fieldOrders: fieldOrders,
      startAt: startAt,
      endAt: endAt,
      limit: limit,
      limitType: limitType,
      offset: offset,
      projection: projection,
      kindless: kindless,
      requireConsistency: requireConsistency,
    );
  }

  _QueryOptions<T> copyWith({
    _ResourcePath? parentPath,
    String? collectionId,
    _FirestoreDataConverter<T>? converter,
    bool? allDescendants,
    List<_FilterInternal>? filters,
    List<_FieldOrder>? fieldOrders,
    _QueryCursor? startAt,
    _QueryCursor? endAt,
    int? limit,
    firestore_v1.StructuredQuery_Projection? projection,
    LimitType? limitType,
    int? offset,
    bool? kindless,
    bool? requireConsistency,
  }) {
    return _QueryOptions<T>(
      parentPath: parentPath ?? this.parentPath,
      collectionId: collectionId ?? this.collectionId,
      converter: converter ?? this.converter,
      allDescendants: allDescendants ?? this.allDescendants,
      filters: filters ?? this.filters,
      fieldOrders: fieldOrders ?? this.fieldOrders,
      startAt: startAt ?? this.startAt,
      endAt: endAt ?? this.endAt,
      limit: limit ?? this.limit,
      projection: projection ?? this.projection,
      limitType: limitType ?? this.limitType,
      offset: offset ?? this.offset,
      kindless: kindless ?? this.kindless,
      requireConsistency: requireConsistency ?? this.requireConsistency,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _QueryOptions<T> &&
            runtimeType == other.runtimeType &&
            parentPath == other.parentPath &&
            collectionId == other.collectionId &&
            converter == other.converter &&
            allDescendants == other.allDescendants &&
            const ListEquality<_FilterInternal>().equals(
              filters,
              other.filters,
            ) &&
            const ListEquality<_FieldOrder>().equals(
              fieldOrders,
              other.fieldOrders,
            ) &&
            startAt == other.startAt &&
            endAt == other.endAt &&
            limit == other.limit &&
            projection == other.projection &&
            limitType == other.limitType &&
            offset == other.offset &&
            kindless == other.kindless &&
            requireConsistency == other.requireConsistency;
  }

  @override
  int get hashCode => Object.hash(
    parentPath,
    collectionId,
    converter,
    allDescendants,
    const ListEquality<_FilterInternal>().hash(filters),
    const ListEquality<_FieldOrder>().hash(fieldOrders),
    startAt,
    endAt,
    limit,
    projection,
    limitType,
    offset,
    kindless,
    requireConsistency,
  );
}
