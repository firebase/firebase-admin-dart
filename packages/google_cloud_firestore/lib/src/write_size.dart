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

part of 'firestore.dart';

/// Maximum UTF-8 REST/JSON request payload size per `BatchWriteRequest` (10 MiB).
@internal
const int maxBatchPayloadBytes = 10 * 1024 * 1024;

/// Conservative placeholder used when sizing writes before async project ID
/// discovery completes (64 ASCII chars > GCP's 30-char max project ID length).
const String _uninitializedProjectIdPlaceholder =
    'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx';

const String _placeholderProjectPrefix =
    'projects/$_uninitializedProjectIdPlaceholder/';

/// Returns the fixed REST/JSON envelope byte overhead for a non-empty
/// [firestore_v1.BatchWriteRequest] (including `"database"` and the `"writes"`
/// array wrapper, minus one byte absorbed into each [estimateWriteByteSize]).
///
/// For any batch with `n >= 1` writes and no `labels` / `requestOptions`:
/// `estimateBatchWriteRequestBaseByteSize(firestore) + sum(estimateWriteByteSize(w))`
/// equals `utf8.encode(jsonEncode(request.toJson())).length`.
@internal
int estimateBatchWriteRequestBaseByteSize(Firestore firestore) {
  final projectId =
      firestore._knownProjectId ?? _uninitializedProjectIdPlaceholder;
  final database = 'projects/$projectId/databases/${firestore.databaseId}';
  // {"database":<database>,"writes":[<w_0>,...,<w_{n-1}>]}
  // = 12 + jsonStr(database) + 11 + sum(w_i) + (n - 1) + 2
  // = (24 + jsonStr(database)) + sum(w_i + 1)
  return 24 + _jsonStringByteLength(database);
}

/// Returns the exact UTF-8 REST/JSON byte contribution of [write] inside
/// `BatchWriteRequest.writes`, including the 1-byte array separator slot.
@internal
int estimateWriteByteSize(firestore_v1.Write write) {
  return _jsonWriteSize(write) + 1;
}

/// Rebinds resource names carrying [_placeholderProjectPrefix] in a
/// pre-materialized [write] to the discovered [projectId].
///
/// Unchanged subtrees (such as large `bytesValue` blobs or maps/arrays without
/// placeholder references) are returned verbatim without copying.
firestore_v1.Write _rebindPlaceholderProjectId(
  firestore_v1.Write write,
  String projectId,
) {
  assert(
    write.transform == null,
    'BulkWriter emits updateTransforms rather than standalone Write.transform',
  );
  final replacementPrefix = 'projects/$projectId/';
  final reboundUpdate = write.update == null
      ? null
      : _rebindDocument(write.update!, replacementPrefix);
  final reboundDelete = write.delete == null
      ? null
      : _rebindResourceName(write.delete!, replacementPrefix);
  final reboundUpdateTransforms = _rebindFieldTransforms(
    write.updateTransforms,
    replacementPrefix,
  );

  if (identical(reboundUpdate, write.update) &&
      identical(reboundDelete, write.delete) &&
      identical(reboundUpdateTransforms, write.updateTransforms)) {
    return write;
  }

  return firestore_v1.Write(
    update: reboundUpdate,
    delete: reboundDelete,
    updateMask: write.updateMask,
    updateTransforms: reboundUpdateTransforms,
    currentDocument: write.currentDocument,
  );
}

String _rebindResourceName(String name, String replacementPrefix) {
  if (name.startsWith(_placeholderProjectPrefix)) {
    return '$replacementPrefix${name.substring(_placeholderProjectPrefix.length)}';
  }
  return name;
}

firestore_v1.Document _rebindDocument(
  firestore_v1.Document doc,
  String replacementPrefix,
) {
  final reboundName = _rebindResourceName(doc.name, replacementPrefix);
  final reboundFields = _rebindFieldsMap(doc.fields, replacementPrefix);
  if (identical(reboundName, doc.name) &&
      identical(reboundFields, doc.fields)) {
    return doc;
  }
  return firestore_v1.Document(
    name: reboundName,
    fields: reboundFields,
    createTime: doc.createTime,
    updateTime: doc.updateTime,
  );
}

List<firestore_v1.DocumentTransform_FieldTransform> _rebindFieldTransforms(
  List<firestore_v1.DocumentTransform_FieldTransform> transforms,
  String replacementPrefix,
) {
  if (transforms.isEmpty) return transforms;
  List<firestore_v1.DocumentTransform_FieldTransform>? copy;
  for (var i = 0; i < transforms.length; i++) {
    final original = transforms[i];
    final rebound = _rebindFieldTransform(original, replacementPrefix);
    if (!identical(rebound, original)) {
      copy ??= List<firestore_v1.DocumentTransform_FieldTransform>.of(
        transforms,
      );
      copy[i] = rebound;
    }
  }
  return copy ?? transforms;
}

firestore_v1.DocumentTransform_FieldTransform _rebindFieldTransform(
  firestore_v1.DocumentTransform_FieldTransform transform,
  String replacementPrefix,
) {
  final reboundAppend = transform.appendMissingElements == null
      ? null
      : _rebindArrayValue(transform.appendMissingElements!, replacementPrefix);
  final reboundRemove = transform.removeAllFromArray == null
      ? null
      : _rebindArrayValue(transform.removeAllFromArray!, replacementPrefix);

  if (identical(reboundAppend, transform.appendMissingElements) &&
      identical(reboundRemove, transform.removeAllFromArray)) {
    return transform;
  }

  return firestore_v1.DocumentTransform_FieldTransform(
    fieldPath: transform.fieldPath,
    setToServerValue: transform.setToServerValue,
    increment: transform.increment,
    maximum: transform.maximum,
    minimum: transform.minimum,
    appendMissingElements: reboundAppend,
    removeAllFromArray: reboundRemove,
  );
}

Map<String, firestore_v1.Value> _rebindFieldsMap(
  Map<String, firestore_v1.Value> fields,
  String replacementPrefix,
) {
  if (fields.isEmpty) return fields;
  Map<String, firestore_v1.Value>? copy;
  for (final entry in fields.entries) {
    final rebound = _rebindValue(entry.value, replacementPrefix);
    if (!identical(rebound, entry.value)) {
      copy ??= Map<String, firestore_v1.Value>.of(fields);
      copy[entry.key] = rebound;
    }
  }
  return copy ?? fields;
}

firestore_v1.ArrayValue _rebindArrayValue(
  firestore_v1.ArrayValue array,
  String replacementPrefix,
) {
  final values = array.values;
  if (values.isEmpty) return array;
  List<firestore_v1.Value>? copy;
  for (var i = 0; i < values.length; i++) {
    final original = values[i];
    final rebound = _rebindValue(original, replacementPrefix);
    if (!identical(rebound, original)) {
      copy ??= List<firestore_v1.Value>.of(values);
      copy[i] = rebound;
    }
  }
  if (copy == null) return array;
  return firestore_v1.ArrayValue(values: copy);
}

firestore_v1.Value _rebindValue(
  firestore_v1.Value value,
  String replacementPrefix,
) {
  assert(
    value.functionValue == null && value.pipelineValue == null,
    'BulkWriter writes cannot contain pipeline expressions',
  );
  if (value.referenceValue case final r?) {
    final rebound = _rebindResourceName(r, replacementPrefix);
    return identical(rebound, r)
        ? value
        : firestore_v1.Value(referenceValue: rebound);
  }
  if (value.arrayValue case final a?) {
    final rebound = _rebindArrayValue(a, replacementPrefix);
    return identical(rebound, a)
        ? value
        : firestore_v1.Value(arrayValue: rebound);
  }
  if (value.mapValue case final m?) {
    final reboundFields = _rebindFieldsMap(m.fields, replacementPrefix);
    return identical(reboundFields, m.fields)
        ? value
        : firestore_v1.Value(
            mapValue: firestore_v1.MapValue(fields: reboundFields),
          );
  }
  return value;
}

int _jsonStringContentByteLength(String value) {
  var bytes = 0;
  final length = value.length;
  for (var i = 0; i < length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit < 0x80) {
      if (unit < 0x20) {
        // \b, \t, \n, \f, \r escape as 2 bytes; other control chars as \u00xx.
        if (unit == 0x08 ||
            unit == 0x09 ||
            unit == 0x0A ||
            unit == 0x0C ||
            unit == 0x0D) {
          bytes += 2;
        } else {
          bytes += 6;
        }
      } else if (unit == 0x22 || unit == 0x5C) {
        // '"' and '\' escape as 2 bytes.
        bytes += 2;
      } else {
        bytes += 1;
      }
    } else if (unit < 0x800) {
      bytes += 2;
    } else if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 < length) {
        final next = value.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          // Valid UTF-16 surrogate pair encodes as 4 UTF-8 bytes.
          bytes += 4;
          i++;
          continue;
        }
      }
      // Unpaired high surrogate escapes as \udxxx (6 ASCII bytes) in jsonEncode.
      bytes += 6;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      // Unpaired low surrogate escapes as \udxxx (6 ASCII bytes) in jsonEncode.
      bytes += 6;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

int _jsonStringByteLength(String value) =>
    2 + _jsonStringContentByteLength(value);

int _jsonDoubleLiteralSize(double value) {
  if (value.isNaN) return 5; // "NaN"
  if (value.isInfinite) {
    return value.isNegative ? 11 : 10; // "-Infinity" / "Infinity"
  }
  return value.toString().length;
}

int _jsonTimestampByteLength(protobuf_v1.WktTimestamp timestamp) {
  final seconds = timestamp.seconds;
  final nanos = timestamp.nanos;
  if (seconds >= -62135596800 &&
      seconds <= 253402300799 &&
      nanos >= 0 &&
      nanos < 1000000000) {
    if (nanos == 0) return 22; // "YYYY-MM-DDTHH:MM:SSZ"
    if (nanos % 1000000 == 0) return 26; // .mmm
    if (nanos % 1000 == 0) return 29; // .mmmuuu
    return 32; // .mmmuuunnn
  }
  return _jsonStringByteLength(timestamp.toJson() as String);
}

int _jsonLatLngSize(type_v1.LatLng latLng) {
  var size = 2; // {}
  var hasFields = false;
  if (latLng.latitude != 0) {
    size += 11 + _jsonDoubleLiteralSize(latLng.latitude); // "latitude":
    hasFields = true;
  }
  if (latLng.longitude != 0) {
    if (hasFields) size += 1;
    size += 12 + _jsonDoubleLiteralSize(latLng.longitude); // "longitude":
  }
  return size;
}

int _jsonFieldsObjectSize(Map<String, firestore_v1.Value> fields) {
  if (fields.isEmpty) return 2; // {}
  var size = 2 + fields.length - 1; // {} + commas
  for (final entry in fields.entries) {
    size += _jsonStringByteLength(entry.key) + 1 + _jsonValueSize(entry.value);
  }
  return size;
}

int _jsonArrayValueSize(firestore_v1.ArrayValue array) {
  final values = array.values;
  if (values.isEmpty) return 2; // {}
  var size = 13 + values.length - 1; // {"values":[...]} + commas
  for (final value in values) {
    size += _jsonValueSize(value);
  }
  return size;
}

int _jsonMapValueSize(firestore_v1.MapValue map) {
  if (map.fields.isEmpty) return 2; // {}
  return 11 + _jsonFieldsObjectSize(map.fields); // {"fields":...}
}

int _jsonFunctionOrStageSize(
  String name,
  List<firestore_v1.Value> args,
  Map<String, firestore_v1.Value> options,
) {
  // {"name":<name>...}
  var size = 9 + _jsonStringByteLength(name);
  if (args.isNotEmpty) {
    size += 10 + args.length - 1; // ,"args":[...] + commas
    for (final arg in args) {
      size += _jsonValueSize(arg);
    }
  }
  if (options.isNotEmpty) {
    size += 11 + _jsonFieldsObjectSize(options); // ,"options":...
  }
  return size;
}

int _jsonPipelineSize(firestore_v1.Pipeline pipeline) {
  final stages = pipeline.stages;
  var size = 13; // {"stages":[...]}
  if (stages.isNotEmpty) {
    size += stages.length - 1;
    for (final stage in stages) {
      size += _jsonFunctionOrStageSize(stage.name, stage.args, stage.options);
    }
  }
  return size;
}

int _jsonValueSize(firestore_v1.Value value) {
  if (value.nullValue != null) return 18; // {"nullValue":null}
  if (value.booleanValue case final b?) return b ? 21 : 22;
  if (value.integerValue case final i?) return 19 + i.toString().length;
  if (value.doubleValue case final d?) return 16 + _jsonDoubleLiteralSize(d);
  if (value.timestampValue case final ts?) {
    return 19 + _jsonTimestampByteLength(ts);
  }
  if (value.stringValue case final s?) return 16 + _jsonStringByteLength(s);
  if (value.bytesValue case final b?) {
    // {"bytesValue":"<base64>"}
    return 17 + ((b.length + 2) ~/ 3) * 4;
  }
  if (value.referenceValue case final r?) return 19 + _jsonStringByteLength(r);
  if (value.geoPointValue case final g?) return 18 + _jsonLatLngSize(g);
  if (value.arrayValue case final a?) return 15 + _jsonArrayValueSize(a);
  if (value.mapValue case final m?) return 13 + _jsonMapValueSize(m);
  if (value.fieldReferenceValue case final f?) {
    return 24 + _jsonStringByteLength(f);
  }
  if (value.variableReferenceValue case final v?) {
    return 27 + _jsonStringByteLength(v);
  }
  if (value.functionValue case final fn?) {
    return 18 + _jsonFunctionOrStageSize(fn.name, fn.args, fn.options);
  }
  if (value.pipelineValue case final p?) return 18 + _jsonPipelineSize(p);
  return 2; // {}
}

int _jsonFieldTransformSize(
  firestore_v1.DocumentTransform_FieldTransform transform,
) {
  var size = 2; // {}
  var hasFields = false;
  void addField(int fieldSize) {
    if (hasFields) size += 1;
    size += fieldSize;
    hasFields = true;
  }

  if (transform.fieldPath.isNotEmpty) {
    addField(12 + _jsonStringByteLength(transform.fieldPath)); // "fieldPath":
  }
  if (transform.setToServerValue case final serverValue?) {
    addField(
      19 + _jsonStringByteLength(serverValue.value),
    ); // "setToServerValue":
  }
  if (transform.increment case final inc?) {
    addField(12 + _jsonValueSize(inc)); // "increment":
  }
  if (transform.maximum case final maxVal?) {
    addField(10 + _jsonValueSize(maxVal)); // "maximum":
  }
  if (transform.minimum case final minVal?) {
    addField(10 + _jsonValueSize(minVal)); // "minimum":
  }
  if (transform.appendMissingElements case final append?) {
    addField(24 + _jsonArrayValueSize(append)); // "appendMissingElements":
  }
  if (transform.removeAllFromArray case final remove?) {
    addField(21 + _jsonArrayValueSize(remove)); // "removeAllFromArray":
  }
  return size;
}

int _jsonDocumentTransformSize(firestore_v1.DocumentTransform transform) {
  var size = 2; // {}
  var hasFields = false;
  if (transform.document.isNotEmpty) {
    size += 11 + _jsonStringByteLength(transform.document); // "document":
    hasFields = true;
  }
  final fieldTransforms = transform.fieldTransforms;
  if (fieldTransforms.isNotEmpty) {
    if (hasFields) size += 1;
    size += 20 + fieldTransforms.length - 1; // "fieldTransforms":[...]
    for (final ft in fieldTransforms) {
      size += _jsonFieldTransformSize(ft);
    }
  }
  return size;
}

int _jsonDocumentSize(firestore_v1.Document doc) {
  var size = 2; // {}
  var hasFields = false;
  void addField(int fieldSize) {
    if (hasFields) size += 1;
    size += fieldSize;
    hasFields = true;
  }

  if (doc.name.isNotEmpty) {
    addField(7 + _jsonStringByteLength(doc.name)); // "name":
  }
  if (doc.fields.isNotEmpty) {
    addField(9 + _jsonFieldsObjectSize(doc.fields)); // "fields":
  }
  if (doc.createTime case final ct?) {
    addField(13 + _jsonTimestampByteLength(ct)); // "createTime":
  }
  if (doc.updateTime case final ut?) {
    addField(13 + _jsonTimestampByteLength(ut)); // "updateTime":
  }
  return size;
}

int _jsonDocumentMaskSize(firestore_v1.DocumentMask mask) {
  final paths = mask.fieldPaths;
  if (paths.isEmpty) return 2; // {}
  var size = 17 + paths.length - 1; // {"fieldPaths":[...]} + commas
  for (final path in paths) {
    size += _jsonStringByteLength(path);
  }
  return size;
}

int _jsonPreconditionSize(firestore_v1.Precondition precondition) {
  var size = 2; // {}
  var hasFields = false;
  if (precondition.exists case final exists?) {
    size += 9 + (exists ? 4 : 5); // "exists":true/false
    hasFields = true;
  }
  if (precondition.updateTime case final ut?) {
    if (hasFields) size += 1;
    size += 13 + _jsonTimestampByteLength(ut); // "updateTime":
  }
  return size;
}

int _jsonWriteSize(firestore_v1.Write write) {
  var size = 2; // {}
  var hasFields = false;
  void addField(int fieldSize) {
    if (hasFields) size += 1;
    size += fieldSize;
    hasFields = true;
  }

  if (write.update case final update?) {
    addField(9 + _jsonDocumentSize(update)); // "update":
  }
  if (write.delete case final delete?) {
    addField(9 + _jsonStringByteLength(delete)); // "delete":
  }
  if (write.transform case final transform?) {
    addField(12 + _jsonDocumentTransformSize(transform)); // "transform":
  }
  if (write.updateMask case final mask?) {
    addField(13 + _jsonDocumentMaskSize(mask)); // "updateMask":
  }
  if (write.updateTransforms.isNotEmpty) {
    var transformsSize =
        21 + write.updateTransforms.length - 1; // "updateTransforms":[...]
    for (final ft in write.updateTransforms) {
      transformsSize += _jsonFieldTransformSize(ft);
    }
    addField(transformsSize);
  }
  if (write.currentDocument case final precondition?) {
    addField(18 + _jsonPreconditionSize(precondition)); // "currentDocument":
  }
  return size;
}
