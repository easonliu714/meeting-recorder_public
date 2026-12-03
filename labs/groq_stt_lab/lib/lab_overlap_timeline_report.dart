import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'groq_chunk_clock_contract.dart';
import 'groq_provider_raw_timeline.dart';
import 'lab_audio_pipeline.dart';
import 'lab_segmented_stt_bundle.dart';

/// One complete, independently source-bound Part. Multiple Parts use
/// explicitly ordered logical offsets, not Recorder hardware PTS.
final class LabOverlapPartInput {
  const LabOverlapPartInput({
    required this.sourceSha256,
    required this.logicalStartMs,
    required this.durationMs,
    required this.staged,
    required this.bundle,
  });
  final String sourceSha256;
  final int logicalStartMs;
  final int durationMs;
  final List<LabStagedChunk> staged;
  final LabSegmentedSttBundle bundle;
}

/// A reversible offline review, not a final transcript or acoustic proof.
final class LabOverlapTimelineReport {
  const LabOverlapTimelineReport._(this.originalCount, this.pairCount,
      this.derivedCount, this.unresolvedContextCount, this.text, this.resolution);
  final int originalCount;
  final int pairCount;
  final int derivedCount;
  final int unresolvedContextCount;
  final String text;
  /// Immutable source candidates, pair provenance and chronological retained
  /// candidates from the same checked report; never reconstructed from TXT.
  final GroqOverlapResolution resolution;
  String get sourceBindingSha256 => sha256.convert(utf8.encode(text)).toString();
  static const maxRawBytes = 28 * 1024 * 1024;
  static const maxSegments = 20000;
  static final _sha = RegExp(r'^[a-f0-9]{64}$');

  static LabOverlapTimelineReport build(List<LabOverlapPartInput> parts) {
    if (parts.isEmpty || parts.length > 12) {
      throw StateError('LAB_OVERLAP_PART_COUNT_HOLD');
    }
    final clocks = <GroqChunkClock>[];
    final raws = <String>[];
    final provenance = StringBuffer();
    final seen = <String>{};
    var logicalEnd = 0, rawBytes = 0, segmentCount = 0;
    for (var p = 0; p < parts.length; p++) {
      final input = parts[p];
      final bundle = input.bundle;
      final staged = input.staged;
      final sha = input.sourceSha256;
      if (!_sha.hasMatch(sha) || !seen.add(sha) ||
          input.logicalStartMs != logicalEnd || input.durationMs <= 0 ||
          input.durationMs > 48 * 3600 * 1000 ||
          staged.isEmpty || staged.length > 1000 ||
          staged.last.coreEndMs != input.durationMs ||
          !bundle.complete || bundle.sourceSha256 != sha ||
          bundle.expectedCount != staged.length ||
          bundle.chunks.length != staged.length ||
          bundle.manifest['source_sha256'] != sha ||
          bundle.manifest['expected_chunks'] != staged.length ||
          bundle.manifest['saved_chunks'] != staged.length ||
          bundle.manifest['complete'] != true) {
        throw StateError('LAB_OVERLAP_SOURCE_OR_COMPLETE_HOLD');
      }
      final entries = bundle.manifest['chunks'];
      if (entries is! List || entries.length != staged.length) {
        throw StateError('LAB_OVERLAP_SOURCE_OR_COMPLETE_HOLD');
      }
      final part = 'part_' + (p + 1).toString();
      provenance.writeln('PART ' + part + ' sha256=' + sha +
          ' logical_start_ms=' + logicalEnd.toString() +
          ' duration_ms=' + input.durationMs.toString() +
          ' raw_source=' + bundle.manifest['raw_source'].toString());
      for (var i = 0; i < staged.length; i++) {
        final s = staged[i];
        final entry = entries[i];
        final n = (i + 1).toString().padLeft(3, '0');
        final rawName = 'raw/chunk_' + n + '.verbose.json';
        final textName = 'transcripts/chunk_' + n + '.txt';
        if (entry is! Map<String, Object?> ||
            entry['index'] != i + 1 || bundle.chunks[i].index != i ||
            entry['core_start_ms'] != s.coreStartMs ||
            entry['core_end_ms'] != s.coreEndMs ||
            entry['wire_start_ms'] != s.wireStartMs ||
            entry['wire_end_ms'] != s.wireEndMs ||
            entry['overlap_before_ms'] != s.coreStartMs - s.wireStartMs ||
            !_sha.hasMatch(s.sha256Hex) || entry['wire_sha256'] != s.sha256Hex ||
            entry['raw_file'] != rawName || entry['transcript_file'] != textName ||
            s.byteCount < 45 || s.byteCount >= 22500000) {
          throw StateError('LAB_OVERLAP_CLOCK_OR_WIRE_HOLD');
        }
        final bytes = bundle.files[rawName], textBytes = bundle.files[textName];
        if (bytes == null || textBytes == null || bytes.isEmpty ||
            bytes.length > LabSegmentedSttBundle.maxRawBytes ||
            sha256.convert(bytes).toString() != entry['raw_sha256'] ||
            sha256.convert(textBytes).toString() != entry['text_sha256']) {
          throw StateError('LAB_OVERLAP_RAW_SHA_HOLD');
        }
        rawBytes += bytes.length;
        if (rawBytes > maxRawBytes || clocks.length >= 1000) {
          throw StateError('LAB_OVERLAP_RESOURCE_HOLD');
        }
        final raw = utf8.decode(bytes, allowMalformed: false);
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic> || decoded['segments'] is! List ||
            decoded['text'] != utf8.decode(textBytes, allowMalformed: false) ||
            decoded['text'] != bundle.chunks[i].text) {
          throw StateError('LAB_OVERLAP_RAW_SHA_HOLD');
        }
        segmentCount += (decoded['segments'] as List).length;
        if (segmentCount > maxSegments) {
          throw StateError('LAB_OVERLAP_RESOURCE_HOLD');
        }
        clocks.add(GroqChunkClock(
          partId: part, partSha256: sha, partGlobalStartMs: logicalEnd,
          partDurationMs: input.durationMs, coreStartMs: s.coreStartMs,
          coreEndMs: s.coreEndMs, wireStartMs: s.wireStartMs,
          wireEndMs: s.wireEndMs, byteCount: s.byteCount));
        raws.add(raw);
        provenance.writeln('  CHUNK ' + clocks.length.toString() +
            ' local_index=' + (i + 1).toString() +
            ' core_ms=' + s.coreStartMs.toString() + '-' + s.coreEndMs.toString() +
            ' wire_ms=' + s.wireStartMs.toString() + '-' + s.wireEndMs.toString() +
            ' overlap_ms=' + (s.coreStartMs - s.wireStartMs).toString() +
            ' wire_sha256=' + s.sha256Hex +
            ' raw_sha256=' + entry['raw_sha256'].toString());
      }
      logicalEnd += input.durationMs;
    }
    if (parts.length > 1 && logicalEnd > 7200000) {
      throw StateError('LAB_OVERLAP_PART_DURATION_HOLD');
    }
    final result = GroqProviderRawTimeline.resolveExactOverlap(
        chunks: clocks, rawJsonByChunk: raws);
    final unresolved = result.original
        .where((s) => s.requiresOverlapReview).length - result.pairs.length;
    final indices = <GroqRawSegmentCandidate, int>{
      for (var i = 0; i < result.original.length; i++) result.original[i]: i,
    };
    String id(int i) => 'R' + (i + 1).toString().padLeft(3, '0');
    String line(GroqRawSegmentCandidate s) =>
        id(indices[s]!) + ' [' + _clock(s.globalStartMs) + '–' +
        _clock(s.globalEndMs) + '] [' + s.partId + '/Chunk ' +
        (s.chunkIndex + 1).toString() + '] ' +
        (s.requiresOverlapReview ? '[重疊待複核] ' : '') + jsonEncode(s.rawText);
    final out = StringBuffer()
      ..writeln('LAB_OVERLAP_TIMELINE_V1')
      ..writeln('status=EXACT_TEXT_ROUNDED_MS_PROPOSED_NOT_AUDIO_VERIFIED')
      ..writeln('clock=' + (parts.length == 1 ? 'SOURCE_WIRE_GLOBAL_MS' :
          'ORDERED_PART_DURATION_LOGICAL_MS_NOT_RECORDER_PTS'))
      ..writeln('原候選 ' + result.original.length.toString() +
          '；配對 ' + result.pairs.length.toString() +
          '；衍生 ' + result.derived.length.toString() +
          '；重疊待複核 ' + unresolved.toString())
      ..writeln('不同 Part 不假設音訊重疊；原始 Raw 保留；配對不等於聲學證明。')
      ..writeln(provenance.toString())
      ..writeln('=== ORIGINAL CANDIDATES / 原始候選 ===');
    for (final s in result.original) {
      out.writeln(line(s));
    }
    out.writeln('=== PROPOSED PAIRS / 建議配對 ===');
    for (final pair in result.pairs) {
      out.writeln(id(pair.coreCandidateIndex) + ' <- ' +
          id(pair.contextCandidateIndex));
    }
    out.writeln('=== DERIVED REVIEW / 衍生檢視 ===');
    for (final s in result.derived) {
      out.writeln(line(s));
    }
    return LabOverlapTimelineReport._(result.original.length,
        result.pairs.length, result.derived.length, unresolved, out.toString(), result);
  }

  static String _clock(int ms) =>
      (ms ~/ 3600000).toString().padLeft(2, '0') + ':' +
      (ms ~/ 60000 % 60).toString().padLeft(2, '0') + ':' +
      (ms ~/ 1000 % 60).toString().padLeft(2, '0') + '.' +
      (ms % 1000).toString().padLeft(3, '0');
}
