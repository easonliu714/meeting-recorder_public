import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'lab_gemini_source_mapping.dart';
import 'lab_overlap_timeline_report.dart';

/// Immutable app-private proposals. A fresh report is always required to
/// recover; clocks and original text are derived again, not trusted on disk.
/// No API key, audio, Raw JSON, model change or network action belongs here.
final class LabRecoveredMappingDraft {
  const LabRecoveredMappingDraft(this.mapping, this.online);
  final LabGeminiSourceMapping mapping;
  final bool online;
}

final class LabMappingDraftStore {
  const LabMappingDraftStore(this.directory);
  final Directory directory;
  static const _schema = 'LAB_MAPPING_DRAFT_SNAPSHOT_V1';
  static const _maxBytes = 4 * 1024 * 1024;
  static const _maxSnapshots = 1000;

  static Never _hold() => throw StateError('LAB_MAPPING_DRAFT_STORAGE_HOLD');

  String _prefix(LabOverlapTimelineReport report) =>
      'mapping_' + report.sourceBindingSha256 + '_';

  /// Separate exclusive directory for each write; a partial write is never
  /// renamed over an earlier snapshot. Keep incomplete evidence on failure.
  Future<LabRecoveredMappingDraft> save(
      LabOverlapTimelineReport report, LabGeminiSourceMapping mapping,
      {required bool online}) async {
    if (mapping.sourceBindingSha256 != report.sourceBindingSha256) _hold();
    final payload = jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [
        for (final row in mapping.rows)
          {'source_ids': row.sourceIds, 'text': row.text},
      ],
    });
    LabGeminiSourceMapping.parse(report, payload);
    final body = jsonEncode({
      'schema': _schema,
      'source_sha256': report.sourceBindingSha256,
      'online': online,
      'mapping': payload,
    });
    final encoded = utf8.encode(jsonEncode({
      'body': body,
      'sha256': sha256.convert(utf8.encode(body)).toString(),
    }));
    if (encoded.length > _maxBytes) _hold();
    await directory.create(recursive: true);
    final previous = await _snapshots(report);
    if (previous.length >= _maxSnapshots) _hold();
    final stamp = DateTime.now().toUtc().microsecondsSinceEpoch
        .toString().padLeft(20, '0');
    final slot = await directory.createTemp(_prefix(report) + stamp + '_');
    final pending = File(slot.path + Platform.pathSeparator + 'draft.pending');
    final finalFile = File(slot.path + Platform.pathSeparator + 'draft.json');
    await pending.writeAsBytes(encoded, flush: true);
    await pending.rename(finalFile.path);
    final checked = await _read(report, finalFile);
    if (checked.online != online ||
        jsonEncode(checked.mapping.rows.map((r) => [r.sourceIds, r.text]).toList()) !=
        jsonEncode(mapping.rows.map((r) => [r.sourceIds, r.text]).toList())) {
      _hold();
    }
    return checked;
  }

  Future<List<Directory>> _snapshots(LabOverlapTimelineReport report) async {
    final slots = <Directory>[];
    if (!await directory.exists()) return slots;
    final prefix = _prefix(report);
    await for (final entity in directory.list(followLinks: false)) {
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!name.startsWith(prefix)) continue;
      if (entity is! Directory || slots.length >= _maxSnapshots) _hold();
      slots.add(entity);
    }
    slots.sort((a, b) => b.path.compareTo(a.path));
    return slots;
  }

  Future<LabRecoveredMappingDraft?> latest(
      LabOverlapTimelineReport report) async {
    final slots = await _snapshots(report);
    if (slots.isEmpty) return null;
    // Latest invalid/incomplete snapshot must HOLD, never silently restore an
    // older version as if it were the latest user draft.
    final file = File(slots.first.path + Platform.pathSeparator + 'draft.json');
    return _read(report, file);
  }

  Future<LabRecoveredMappingDraft> _read(
      LabOverlapTimelineReport report, File file) async {
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) _hold();
      final handle = await file.open();
      late final List<int> bytes;
      try {
        bytes = await handle.read(_maxBytes + 1);
        if (bytes.isEmpty || bytes.length > _maxBytes ||
            await handle.length() != bytes.length) _hold();
      } finally {
        await handle.close();
      }
      final envelope = jsonDecode(utf8.decode(bytes, allowMalformed: false));
      if (envelope is! Map<String, dynamic> || envelope.length != 2 ||
          envelope['body'] is! String || envelope['sha256'] is! String) _hold();
      final body = envelope['body'] as String;
      if (sha256.convert(utf8.encode(body)).toString() != envelope['sha256']) _hold();
      final value = jsonDecode(body);
      if (value is! Map<String, dynamic> || value.length != 4 ||
          value['schema'] != _schema ||
          value['source_sha256'] != report.sourceBindingSha256 ||
          value['online'] is! bool || value['mapping'] is! String) _hold();
      return LabRecoveredMappingDraft(
          LabGeminiSourceMapping.parse(report, value['mapping'] as String),
          value['online'] as bool);
    } catch (_) {
      _hold();
    }
  }
}

/// One-shot, app-private reservation keyed by the original source digest.
/// A failed or uncertain submission is never automatically retried.
/// This is not a power-loss or directory-fsync durability guarantee.
final class LabMappingSubmissionGuard {
  const LabMappingSubmissionGuard(this.directory);
  final Directory directory;
  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  Future<bool> reserve(String sourceSha256, String bindingSha256) async {
    if (sourceSha256.length != 64 ||
        bindingSha256.length != 64 ||
        !_digest.hasMatch(sourceSha256) ||
        !_digest.hasMatch(bindingSha256)) {
      return false;
    }
    try {
      await directory.create(recursive: true);
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      final marker = File(
          directory.path + Platform.pathSeparator + sourceSha256 + '.json');
      // Exclusive creation is the reservation boundary. Never open an
      // existing marker for writing, even if it is empty or malformed.
      await marker.create(exclusive: true);
      final body = jsonEncode({
        'schema': 'LAB_MAPPING_SUBMISSION_V1',
        'source_sha256': sourceSha256,
        'binding_sha256': bindingSha256,
        'state': 'SUBMIT_UNKNOWN',
      });
      await marker.writeAsString(body, flush: true);
      return await marker.readAsString() == body;
    } catch (_) {
      // Retain any marker created before an I/O failure.
      return false;
    }
  }
}
