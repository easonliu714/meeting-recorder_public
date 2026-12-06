import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'lab_gemini_source_mapping.dart';
import 'lab_overlap_timeline_report.dart';

/// Logical source-bound seek target, not an acoustic or playback receipt.
final class LabTranscriptSeekTarget {
  LabTranscriptSeekTarget._(this.partId, this.sourceSha256,
      this.globalStartMs, this.globalEndMs, this.partLocalStartMs,
      this.partLocalEndMs, this.partDurationMs, this.requiresOverlapReview,
      List<String> ids) : sourceIds = List.unmodifiable(ids);
  final String partId, sourceSha256;
  final int globalStartMs, globalEndMs, partLocalStartMs, partLocalEndMs,
      partDurationMs;
  final bool requiresOverlapReview;
  final List<String> sourceIds;

  /// Preflight only: player must bind actual opened media to the same bytes.
  Future<void> verifySourceFile(File source) async {
    try {
      if (await FileSystemEntity.type(source.path, followLinks: false) !=
          FileSystemEntityType.file) throw StateError('HOLD');
      final before = await source.stat();
      if (before.size <= 0) throw StateError('HOLD');
      final hash = await sha256.bind(source.openRead()).first;
      final after = await source.stat();
      if (after.type != FileSystemEntityType.file ||
          before.size != after.size || before.modified != after.modified ||
          hash.toString() != sourceSha256) throw StateError('HOLD');
    } catch (_) {
      throw StateError('LAB_TRANSCRIPT_SEEK_FILE_HOLD');
    }
  }
}

/// Rebuild and reparse verified evidence; no filename/text matching or clamping.
final class LabTranscriptSeekPlan {
  LabTranscriptSeekPlan._(this.sourceBindingSha256,
      List<LabTranscriptSeekTarget> targets) : targets = List.unmodifiable(targets);
  final String sourceBindingSha256;
  final List<LabTranscriptSeekTarget> targets;
  static Never _hold() => throw StateError('LAB_TRANSCRIPT_SEEK_SOURCE_HOLD');
  static LabTranscriptSeekPlan build({
    required List<LabOverlapPartInput> parts,
    required LabGeminiSourceMapping mapping,
  }) {
    final snapshot = List<LabOverlapPartInput>.of(parts);
    final report = LabOverlapTimelineReport.build(snapshot);
    if (report.sourceBindingSha256 != mapping.sourceBindingSha256) _hold();
    final checked = LabGeminiSourceMapping.parse(report, jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [for (final row in mapping.rows)
        {'source_ids': row.sourceIds, 'text': row.text}],
    }));
    final byPart = <String, LabOverlapPartInput>{
      for (var i = 0; i < snapshot.length; i++)
        'part_${i + 1}': snapshot[i],
    };
    final targets = <LabTranscriptSeekTarget>[];
    for (final row in checked.rows) {
      final id = row.sourceCandidates.first.partId;
      final part = byPart[id];
      if (part == null || row.sourceCandidates.any((s) => s.partId != id)) _hold();
      final start = row.startMs - part.logicalStartMs;
      final end = row.endMs - part.logicalStartMs;
      if (start < 0 || end <= start || end > part.durationMs) _hold();
      targets.add(LabTranscriptSeekTarget._(id, part.sourceSha256,
        row.startMs, row.endMs, start, end, part.durationMs,
        row.sourceCandidates.any((s) => s.requiresOverlapReview), row.sourceIds));
    }
    return LabTranscriptSeekPlan._(report.sourceBindingSha256, targets);
  }
}
