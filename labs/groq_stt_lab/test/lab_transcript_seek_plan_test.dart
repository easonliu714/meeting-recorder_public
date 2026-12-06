import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:groq_stt_lab/lab_gemini_source_mapping.dart';
import 'package:groq_stt_lab/lab_overlap_timeline_report.dart';
import 'package:groq_stt_lab/lab_transcript_seek_plan.dart';
import 'lab_overlap_timeline_report_test.dart' as fixture;

LabGeminiSourceMapping mapping(LabOverlapTimelineReport report) {
  final request = jsonDecode(LabGeminiSourceMapping.requestJson(report)) as Map;
  return LabGeminiSourceMapping.parse(report, jsonEncode({
    'schema': LabGeminiSourceMapping.schema,
    'source_sha256': report.sourceBindingSha256,
    'segments': [for (final s in request['sources'] as List)
      {'source_ids': [s['id']], 'text': s['text']}],
  }));
}

void main() {
  test('separate Part-local clocks for identical text and stale binding HOLD', () {
    final s = fixture.stages(1, 5000);
    final raw = {0: fixture.raw(10, 11, '相同')};
    final a = fixture.input(fixture.digest('A'), 0, s, raw);
    final b = fixture.input(fixture.digest('B'), 60000, s, raw);
    final report = LabOverlapTimelineReport.build([a, b]);
    final draft = mapping(report);
    final plan = LabTranscriptSeekPlan.build(parts: [a, b], mapping: draft);
    expect(plan.targets.length, 2);
    expect(plan.targets.last.globalStartMs, 70000);
    expect(plan.targets.last.partLocalStartMs, 10000);
    expect(plan.targets.last.partLocalEndMs, 11000);
    expect(plan.targets.last.sourceSha256, fixture.digest('B'));
    expect(plan.targets.last.partId, 'part_2');
    expect(() => plan.targets.clear(), throwsUnsupportedError);
    expect(() => LabTranscriptSeekPlan.build(parts: [a], mapping: draft), throwsStateError);
    expect(LabOverlapTimelineReport.build([a, b]).text, report.text);
  });

  test('cross-core interval remains complete and unresolved', () {
    final s = fixture.stages(2, 5000);
    final p = fixture.input(fixture.digest('A'), 0, s, {
      0: fixture.raw(10, 11, '相同'),
      1: fixture.raw(4.5, 5.4, '跨越'),
    });
    final report = LabOverlapTimelineReport.build([p]);
    final plan = LabTranscriptSeekPlan.build(parts: [p], mapping: mapping(report));
    expect(plan.targets.last.partLocalStartMs, 59500);
    expect(plan.targets.last.partLocalEndMs, 60400);
    expect(plan.targets.last.requiresOverlapReview, isTrue);
  });

  test('read-only file verification rejects same-length changes and missing file', () async {
    final dir = await Directory.systemTemp.createTemp('lab_seek_test_');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/sample');
    await f.writeAsString('fixture-A');
    final p = fixture.input(fixture.digest('fixture-A'), 0,
      fixture.stages(1, 5000), {0: fixture.raw(10, 11, '原文')});
    final report = LabOverlapTimelineReport.build([p]);
    final t = LabTranscriptSeekPlan.build(parts: [p], mapping: mapping(report)).targets.single;
    await t.verifySourceFile(f);
    expect(await f.readAsString(), 'fixture-A');
    await f.writeAsString('fixture-B', flush: true);
    await expectLater(t.verifySourceFile(f), throwsStateError);
    expect(await f.readAsString(), 'fixture-B');
    await expectLater(t.verifySourceFile(File('${dir.path}/absent')), throwsStateError);
  });
}
