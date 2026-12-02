import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:groq_stt_lab/lab_audio_pipeline.dart';
import 'package:groq_stt_lab/lab_groq_ai_review_panel.dart';
import 'package:groq_stt_lab/lab_overlap_timeline_report.dart';
import 'package:groq_stt_lab/lab_segmented_stt_bundle.dart';
import 'package:groq_stt_lab/lab_segmented_stt_zip_import.dart';

String digest(String text) => sha256.convert(utf8.encode(text)).toString();
String raw(double start, double end, String text) =>
    jsonEncode({'text': text, 'segments': [
      {'start': start, 'end': end, 'text': text}
    ]});
List<LabStagedChunk> stages(int count, int overlap) => [
  for (var i = 0; i < count; i++)
    LabStagedChunk(file: File('synthetic_wire_' + i.toString()),
      byteCount: 1920044, sha256Hex: digest('wire ' + i.toString() + ' ' + overlap.toString()),
      coreStartMs: i * 60000, coreEndMs: (i + 1) * 60000,
      wireStartMs: i == 0 ? 0 : i * 60000 - overlap,
      wireEndMs: (i + 1) * 60000),
];
Map<int,String> hashes(Map<int,String> raw) =>
    raw.map((i, text) => MapEntry(i, digest(text)));
LabOverlapPartInput input(String sha, int offset, List<LabStagedChunk> s,
    Map<int,String> r) => LabOverlapPartInput(sourceSha256: sha,
      logicalStartMs: offset, durationMs: s.last.coreEndMs, staged: s,
      bundle: LabSegmentedSttBundle.build(staged: s, sourceSha256: sha,
        savedRawByIndex: r, savedRawShaByIndex: hashes(r),
        unverifiedImportedZip: true));

void main() {
  test('v53 source-bound 5s and 2s pairs retain original and reject wrong plan', () {
    for (final overlap in [2000, 5000]) {
      final s = stages(2, overlap);
      final sha = digest('source');
      final r = {0: raw(59, 59.8, '相同發言'),
        1: raw(overlap / 1000 - 1, overlap / 1000 - 0.2, '相同發言')};
      final p = input(sha, 0, s, r);
      final report = LabOverlapTimelineReport.build([p]);
      expect(report.originalCount, 2);
      expect(report.pairCount, 1);
      expect(report.derivedCount, 1);
      expect(report.text, contains('R001 <- R002'));
      expect(report.text, contains('00:00:59.000'));
      expect(report.text, contains(digest(r[1]!)));
      expect(utf8.decode(p.bundle.files['raw/chunk_002.verbose.json']!), r[1]);
      final other = stages(2, overlap == 2000 ? 5000 : 2000);
      expect(() => LabSegmentedSttZipImport.parse(
        zipBytes: p.bundle.encodeZip(), staged: other, sourceSha256: sha),
        throwsStateError);
      expect(() => LabOverlapTimelineReport.build([
        LabOverlapPartInput(sourceSha256: sha, logicalStartMs: 0,
          durationMs: 120000, staged: other, bundle: p.bundle)
      ]), throwsStateError);
    }
  });

  test('v53 partial, mutated raw and out-of-wire evidence HOLD', () {
    final s = stages(2, 5000), sha = digest('source');
    final left = raw(59, 59.8, '原始發言');
    final right = raw(4, 4.8, '原始發言');
    expect(() => LabOverlapTimelineReport.build([input(sha, 0, s, {0:left})]),
      throwsStateError);
    final p = input(sha, 0, s, {0:left, 1:right});
    p.bundle.files['raw/chunk_002.verbose.json']![0] = 0;
    expect(() => LabOverlapTimelineReport.build([p]), throwsStateError);
    expect(() => LabOverlapTimelineReport.build([
      input(sha, 0, s, {0:left, 1:raw(65, 65.1, '越界')})
    ]), throwsStateError);
  });

  test('v53 ordered distinct Parts use logical offsets without cross-Part dedup', () {
    final first = input(digest('part1'), 0, stages(1, 5000),
      {0:raw(58, 59, '相同發言')});
    final second = input(digest('part2'), 60000, stages(1, 5000),
      {0:raw(0, 1, '相同發言')});
    final report = LabOverlapTimelineReport.build([first, second]);
    expect(report.originalCount, 2);
    expect(report.pairCount, 0);
    expect(report.derivedCount, 2);
    expect(report.text, contains('00:01:00.000–00:01:01.000'));
    expect(report.text, contains('ORDERED_PART_DURATION_LOGICAL_MS_NOT_RECORDER_PTS'));
    expect(() => LabOverlapTimelineReport.build([second, first]), throwsStateError);
    expect(() => LabOverlapTimelineReport.build([first,
      input(first.sourceSha256, 60000, stages(1, 5000),
        {0:raw(0, 1, '相同發言')})]), throwsStateError);
  });

  testWidgets('v53 preview works without provider keys and incomplete input HOLD',
      (tester) async {
    final sha = digest('source'), s = stages(2, 5000);
    for (final complete in [true, false]) {
      final r = {0:raw(59, 59.8, '重疊候選'),
        if (complete) 1:raw(4, 4.8, '重疊候選')};
      await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: SingleChildScrollView(child: LabGroqAiReviewPanel(
          key: ValueKey(complete), staged: s, sourceSha256: sha,
          savedRawByIndex: r, savedRawShaByIndex: hashes(r),
          restoreDraftForTest: (_, __) async => null,
        )),
      )));
      await tester.tap(find.byKey(const Key('ai-review-panel')));
      await tester.pumpAndSettle();
      final button = find.byKey(const Key('ai-overlap-timeline'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      if (complete) {
        expect(find.byKey(const Key('overlap-timeline-report')), findsOneWidget);
        expect(find.text('匯出時間軸複核稿'), findsOneWidget);
        await tester.tap(find.text('關閉'));
        await tester.pumpAndSettle();
        expect(find.textContaining('離線時間軸 PASS：原候選 2；配對 1；衍生 1'),
          findsOneWidget);
      } else {
        expect(find.byKey(const Key('overlap-timeline-report')), findsNothing);
        expect(find.textContaining('離線時間軸 HOLD：'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });
}
