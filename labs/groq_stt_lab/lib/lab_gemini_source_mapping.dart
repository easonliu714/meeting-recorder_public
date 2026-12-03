import 'dart:convert';

import 'groq_provider_raw_timeline.dart';
import 'lab_overlap_timeline_report.dart';

/// An AI draft is a separate, source-bound proposal, never a Raw mutation.
/// Times are calculated locally; a model cannot supply or override a clock.
final class LabMappedDraftRow {
  LabMappedDraftRow._(List<String> ids, List<GroqRawSegmentCandidate> sources,
      this.text)
      : sourceIds = List.unmodifiable(ids), sourceCandidates = List.unmodifiable(sources);
  final List<String> sourceIds;
  final List<GroqRawSegmentCandidate> sourceCandidates;
  final String text;
  int get startMs => sourceCandidates.first.globalStartMs;
  int get endMs => sourceCandidates.map((s) => s.globalEndMs)
      .reduce((a, b) => a > b ? a : b);
}

final class LabGeminiSourceMapping {
  LabGeminiSourceMapping._(this.sourceBindingSha256, List<LabMappedDraftRow> rows)
      : rows = List.unmodifiable(rows);
  final String sourceBindingSha256;
  final List<LabMappedDraftRow> rows;
  static const schema = 'LAB_GEMINI_SOURCE_MAPPING_V1';
  static const maxTextChars = 30000;
  static const maxJsonChars = 1000000;

  static Never _hold(String reason) =>
      throw StateError('LAB_GEMINI_MAPPING_${reason}_HOLD');

  static Map<String, GroqRawSegmentCandidate> _retained(
      LabOverlapTimelineReport report) {
    final original = report.resolution.original;
    final ids = <GroqRawSegmentCandidate, String>{
      for (var i = 0; i < original.length; i++)
        original[i]: 'R' + (i + 1).toString().padLeft(3, '0'),
    };
    final retained = <String, GroqRawSegmentCandidate>{
      for (final s in report.resolution.derived) ids[s]!: s,
    };
    if (retained.isEmpty || retained.length > LabOverlapTimelineReport.maxSegments ||
        retained.values.fold<int>(0, (n, s) => n + s.rawText.length) > maxTextChars) {
      _hold('RESOURCE');
    }
    return retained;
  }

  /// Deterministic source-only payload for explicit review; no network call.
  static String requestJson(LabOverlapTimelineReport report) {
    final retained = _retained(report);
    final json = jsonEncode({
      'schema': schema,
      'source_sha256': report.sourceBindingSha256,
      'sources': [
        for (final e in retained.entries) {
          'id': e.key,
          'part_id': e.value.partId,
          'text': e.value.rawText,
          'requires_overlap_review': e.value.requiresOverlapReview,
        },
      ],
    });
    if (json.length > maxJsonChars) _hold('RESOURCE');
    return json;
  }

  static bool _keys(Map<dynamic, dynamic> map, Set<String> keys) =>
      map.length == keys.length && map.keys.every(keys.contains);

  /// The response must cover every retained source in chronological order.
  /// Unknown, duplicate, missing or reordered IDs, extra keys including
  /// AI-invented timestamps, cross-Part groups, and altered unresolved
  /// candidates all fail closed. Exact-pair context remains in v53 evidence.
  static LabGeminiSourceMapping parse(
      LabOverlapTimelineReport report, String responseJson) {
    if (responseJson.isEmpty || responseJson.length > maxJsonChars) {
      _hold('RESOURCE');
    }
    final retained = _retained(report);
    Object? decoded;
    try {
      decoded = jsonDecode(responseJson);
    } on FormatException {
      _hold('JSON');
    }
    if (decoded is! Map<String, dynamic> ||
        !_keys(decoded, {'schema', 'source_sha256', 'segments'}) ||
        decoded['schema'] != schema || decoded['segments'] is! List) {
      _hold('SCHEMA');
    }
    if (decoded['source_sha256'] != report.sourceBindingSha256) {
      _hold('SOURCE');
    }
    final segments = decoded['segments'] as List;
    if (segments.isEmpty || segments.length > retained.length) _hold('COVERAGE');
    final ordered = retained.keys.toList(growable: false);
    final rows = <LabMappedDraftRow>[];
    var index = 0, totalChars = 0;
    for (final item in segments) {
      if (item is! Map<String, dynamic> ||
          !_keys(item, {'source_ids', 'text'}) ||
          item['source_ids'] is! List || item['text'] is! String) {
        _hold('SCHEMA');
      }
      final ids = item['source_ids'] as List;
      final text = item['text'] as String;
      totalChars += text.length;
      if (text.trim().isEmpty || totalChars > maxTextChars) _hold('RESOURCE');
      if (ids.isEmpty || ids.length > ordered.length - index) _hold('COVERAGE');
      final sources = <GroqRawSegmentCandidate>[];
      final checkedIds = <String>[];
      for (final id in ids) {
        if (id is! String || id != ordered[index]) _hold('COVERAGE');
        checkedIds.add(id);
        sources.add(retained[id]!);
        index++;
      }
      if (sources.any((s) => s.partId != sources.first.partId)) _hold('PART');
      // Do not let an AI paraphrase or group an unresolved context candidate.
      if (sources.any((s) => s.requiresOverlapReview) &&
          (sources.length != 1 || text != sources.single.rawText)) {
        _hold('UNRESOLVED');
      }
      rows.add(LabMappedDraftRow._(checkedIds, sources, text));
    }
    if (index != ordered.length) _hold('COVERAGE');
    return LabGeminiSourceMapping._(report.sourceBindingSha256, rows);
  }
}
