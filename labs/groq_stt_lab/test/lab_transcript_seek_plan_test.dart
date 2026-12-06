import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:groq_stt_lab/lab_groq_ai_review_panel.dart';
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
  testWidgets('explicit offline transcript playback uses exact source and stop',
      (tester) async {
    const channel = MethodChannel('groq_stt_lab/offline_audio');
    final source = fixture.digest('source');
    final s = fixture.stages(1, 5000);
    final raw = {0: fixture.raw(10, 11, '原文')};
    final report = LabOverlapTimelineReport.build([
      fixture.input(source, 0, s, raw, unverifiedImportedZip: false),
    ]);
    final json = jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [{'source_ids': ['R001'], 'text': '原文'}],
    });
    final calls = <MethodCall>[];
    final pending = Completer<Map<String, Object?>>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'labTranscriptPreview') return pending.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: LabGroqAiReviewPanel(staged: s, sourceSha256: source,
        sourceFile: File('selected.wav'), savedRawByIndex: raw,
        savedRawShaByIndex: fixture.hashes(raw), restoreDraftForTest: (_, __) async => null,
        readMappingJsonForTest: () async => json)))));
    Future<void> tap(String key) async {
      final f = find.byKey(Key(key));
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }
    await tap('ai-review-panel');
    await tap('ai-import-mapping-offline');
    expect(calls, isEmpty);
    await tester.tap(find.text('逐字稿定位播放（不連線）'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tap('transcript-play-0');
    expect(calls.single.method, 'labTranscriptPreview');
    expect(calls.single.arguments, {
      'sourcePath': 'selected.wav', 'sha256': source,
      'startMs': 10000, 'endMs': 11000, 'durationMs': 60000,
    });
    await tester.tap(find.text('停止播放'));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'labTranscriptPreviewStop');
    pending.complete({'requestedMs': 10000, 'seekMs': 10000,
      'positionMs': 10500, 'stopped': true});
    await tester.pumpAndSettle();
    expect(find.textContaining('實際定位 00:00:10.000'), findsOneWidget);
    // An out-of-range native receipt cannot be shown as a completed preview.
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'labTranscriptPreview') {
        return {'requestedMs': 10000, 'seekMs': 10000,
          'positionMs': 12000, 'stopped': false};
      }
      return null;
    });
    await tap('transcript-play-0');
    expect(find.textContaining('定位播放 HOLD'), findsOneWidget);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'labTranscriptPreview') {
        throw PlatformException(code: 'LAB_TRANSCRIPT_SHA_HOLD');
      }
      return null;
    });
    await tap('transcript-play-0');
    expect(find.textContaining('定位播放 HOLD'), findsOneWidget);
    await tester.tap(find.text('關閉'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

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
