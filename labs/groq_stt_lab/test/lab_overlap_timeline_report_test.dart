import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:groq_stt_lab/lab_audio_pipeline.dart';
import 'package:groq_stt_lab/lab_groq_ai_review_panel.dart';
import 'package:groq_stt_lab/lab_overlap_timeline_report.dart';
import 'package:groq_stt_lab/lab_gemini_source_mapping.dart';
import 'package:groq_stt_lab/lab_mapping_draft_store.dart';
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
    Map<int,String> r, {bool unverifiedImportedZip = true}) =>
    LabOverlapPartInput(sourceSha256: sha,
      logicalStartMs: offset, durationMs: s.last.coreEndMs, staged: s,
      bundle: LabSegmentedSttBundle.build(staged: s, sourceSha256: sha,
        savedRawByIndex: r, savedRawShaByIndex: hashes(r),
        unverifiedImportedZip: unverifiedImportedZip));

// Keep UI interactions and assertions in the widget test's FakeAsync zone.
// Yield to real file I/O separately, then pump FakeAsync continuations.
// Awaiting a FakeAsync-created Completer inside runAsync can deadlock.
Future<void> pumpUntilMapping(WidgetTester tester,
    bool Function() ready, String label) async {
  for (var i = 0; i < 250; i++) {
    await tester.pump();
    if (ready()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }
  fail('Mapping UI did not reach expected state: ' + label);
}

// Top-level isolate entry point: pass only sendable values and reconstruct
// the actual filesystem guard independently in each worker.
Future<void> mappingReservationWorker(List<Object> args) async {
  final ready = args[0] as SendPort;
  final result = args[1] as SendPort;
  final start = ReceivePort();
  try {
    ready.send(start.sendPort);
    await start.first;
    final binding = args[4] as String;
    final reserved = await LabMappingSubmissionGuard(Directory(args[2] as String))
        .reserve(args[3] as String, binding);
    result.send([reserved, binding]);
  } finally {
    start.close();
  }
}

void main() {

  test('B01-G1 exclusive source reservation survives reopen', () async {
    final dir = await Directory.systemTemp.createTemp('mapping_submit_');
    addTearDown(() => dir.delete(recursive: true));
    final source = digest('source');
    final binding = digest('binding');
    final guard = LabMappingSubmissionGuard(dir);
    expect(await guard.reserve(source, binding), isTrue);
    final marker = dir.listSync().whereType<File>().single;
    expect(marker.uri.pathSegments.last, source + '.json');
    final before = await marker.readAsString();
    expect(jsonDecode(before), {
      'schema': 'LAB_MAPPING_SUBMISSION_V1',
      'source_sha256': source,
      'binding_sha256': binding,
      'state': 'SUBMIT_UNKNOWN',
    });
    final reopened = LabMappingSubmissionGuard(dir);
    expect(await reopened.reserve(source, binding), isFalse);
    expect(await reopened.reserve(source, digest('changed')), isFalse);
    expect(await marker.readAsString(), before);
    expect(await reopened.reserve(digest('other'), binding), isTrue);
    expect(dir.listSync().length, 2);
  });

  test('B01-G1 invalid digests and storage errors fail closed', () async {
    final dir = await Directory.systemTemp.createTemp('mapping_submit_');
    addTearDown(() => dir.delete(recursive: true));
    final child = Directory(dir.path + Platform.pathSeparator + 'markers');
    final guard = LabMappingSubmissionGuard(child);
    final source = digest('source');
    final binding = digest('binding');
    expect(await guard.reserve('../invalid', binding), isFalse);
    expect(await guard.reserve(source, binding.toUpperCase()), isFalse);
    expect(await guard.reserve(source + '\n', binding), isFalse);
    expect(await guard.reserve(source, ''), isFalse);
    expect(await child.exists(), isFalse);
    final obstruction = File(child.path);
    await obstruction.writeAsString('retain', flush: true);
    expect(await guard.reserve(source, binding), isFalse);
    expect(await obstruction.readAsString(), 'retain');
  });

  test('B01-G4 independent isolates race the same durable source', () async {
    final dir = await Directory.systemTemp.createTemp('mapping_race_');
    addTearDown(() => dir.delete(recursive: true));
    final source = digest('race source');
    final bindingA = digest('race binding A');
    final bindingB = digest('race binding B');
    final path = dir.path;
    final ready = ReceivePort();
    final results = ReceivePort();
    final workers = <Isolate>[];
    try {
      // Both isolates announce readiness before either is released.
      final startPorts = ready.take(2).cast<SendPort>().toList();
      final outcomes = results.take(2).toList();
      for (final binding in [bindingA, bindingB]) {
        workers.add(await Isolate.spawn(
            mappingReservationWorker,
            [ready.sendPort, results.sendPort, path, source, binding]));
      }
      for (final port in await startPorts.timeout(const Duration(seconds: 10))) {
        port.send(true);
      }
      final values = await outcomes.timeout(const Duration(seconds: 10));
      expect(values.where((v) => (v as List)[0] == true).length, 1);
      expect(values.where((v) => (v as List)[0] == false).length, 1);
      final winner = values.singleWhere((v) => (v as List)[0] == true) as List;
      final marker = dir.listSync().whereType<File>().single;
      expect(dir.listSync().length, 1);
      expect(marker.uri.pathSegments.last, source + '.json');
      final before = await marker.readAsString();
      expect(jsonDecode(before), {
        'schema': 'LAB_MAPPING_SUBMISSION_V1',
        'source_sha256': source,
        'binding_sha256': winner[1],
        'state': 'SUBMIT_UNKNOWN',
      });
      final reopened = LabMappingSubmissionGuard(dir);
      expect(await reopened.reserve(source, digest('new binding')), isFalse);
      expect(await marker.readAsString(), before);
      expect(await reopened.reserve(digest('different source'), bindingA), isTrue);
      expect(dir.listSync().length, 2);
    } finally {
      for (final worker in workers) {
        worker.kill(priority: Isolate.immediate);
      }
      ready.close();
      results.close();
    }
  });

  test('B01-G4 malformed and obstructed reservations retain original bytes',
      () async {
    final dir = await Directory.systemTemp.createTemp('mapping_corrupt_');
    addTearDown(() => dir.delete(recursive: true));
    final guard = LabMappingSubmissionGuard(dir);
    final binding = digest('valid binding');
    final cases = <List<int>>[
      [],
      utf8.encode('{"schema":"LAB_MAPPING'),
      [0xff, 0xfe, 0x00, 0x81],
      utf8.encode('{"state":"CORRUPT"}'),
    ];
    for (var i = 0; i < cases.length; i++) {
      final source = digest('corrupt source ' + i.toString());
      final marker = File(dir.path + Platform.pathSeparator + source + '.json');
      await marker.writeAsBytes(cases[i], flush: true);
      expect(await guard.reserve(source, binding), isFalse);
      expect(await marker.readAsBytes(), cases[i]);
    }
    final blockedSource = digest('directory obstruction');
    final obstruction = Directory(
        dir.path + Platform.pathSeparator + blockedSource + '.json');
    await obstruction.create();
    expect(await guard.reserve(blockedSource, binding), isFalse);
    expect(await obstruction.exists(), isTrue);
    expect(await obstruction.list().isEmpty, isTrue);
    final invalidRoot = File(dir.path + Platform.pathSeparator + 'invalid_root');
    await invalidRoot.writeAsString('preserve', flush: true);
    expect(await LabMappingSubmissionGuard(Directory(invalidRoot.path))
        .reserve(digest('io source'), binding), isFalse);
    expect(await invalidRoot.readAsString(), 'preserve');
    expect(await guard.reserve(digest('new valid source'), binding), isTrue);
    expect(dir.listSync().length, cases.length + 3);
  });

  test('v55 immutable mapping snapshots restore by exact report after reopen',
      () async {
    final dir = await Directory.systemTemp.createTemp('mapping_store_');
    addTearDown(() => dir.delete(recursive: true));
    final s = stages(1, 5000);
    final r = {0: raw(10, 11, '原文')};
    final report = LabOverlapTimelineReport.build([input(digest('source'), 0, s, r)]);
    final other = LabOverlapTimelineReport.build([input(digest('other'), 0, s, r)]);
    LabGeminiSourceMapping proposal(String text) =>
      LabGeminiSourceMapping.parse(report, jsonEncode({
        'schema': LabGeminiSourceMapping.schema,
        'source_sha256': report.sourceBindingSha256,
        'segments': [{'source_ids': ['R001'], 'text': text}],
      }));
    final first = LabMappingDraftStore(dir);
    expect(await first.latest(report), isNull);
    await first.save(report, proposal('第一稿'), online: false);
    await first.save(report, proposal('第二稿'), online: true);
    final reopened = LabMappingDraftStore(dir);
    final saved = (await reopened.latest(report))!;
    expect(saved.online, isTrue);
    expect(saved.mapping.rows.single.text, '第二稿');
    expect(saved.mapping.rows.single.startMs, 10000);
    expect(saved.mapping.rows.single.endMs, 11000);
    expect(saved.mapping.rows.single.sourceCandidates.single.rawText, '原文');
    expect(await reopened.latest(other), isNull);
    await expectLater(reopened.save(other, proposal('錯誤來源'), online: false),
      throwsStateError);
    final slots = dir.listSync().whereType<Directory>().toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    expect(slots.length, 2);
    final older = File(slots.last.path + Platform.pathSeparator + 'draft.json');
    final before = await older.readAsBytes();
    final newest = File(slots.first.path + Platform.pathSeparator + 'draft.json');
    await newest.writeAsString('{"tampered":true}', flush: true);
    await expectLater(reopened.latest(report), throwsStateError);
    expect(await older.readAsBytes(), before);
    expect(await newest.exists(), isTrue);
  });

  testWidgets('v55 explicit save and offline restore reuses verified source',
      (tester) async {
    final source = digest('source');
    final s = stages(1, 5000);
    final r = {0: raw(10, 11, '原文')};
    final report = LabOverlapTimelineReport.build([
      input(source, 0, s, r, unverifiedImportedZip: false),
    ]);
    LabRecoveredMappingDraft? saved;
    String? exported;
    var saves = 0;
    final json = jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [{'source_ids': ['R001'], 'text': '修正稿'}],
    });
    Widget page() => MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: LabGroqAiReviewPanel(staged: s, sourceSha256: source,
        savedRawByIndex: r, savedRawShaByIndex: hashes(r),
        restoreDraftForTest: (_, __) async => null,
        readMappingJsonForTest: () async => json,
        saveMappingForTest: (current, mapping, online) async {
          expect(current.sourceBindingSha256, report.sourceBindingSha256);
          saves++;
          saved = LabRecoveredMappingDraft(mapping, online);
        },
        restoreMappingForTest: (current) async {
          expect(current.sourceBindingSha256, report.sourceBindingSha256);
          return saved;
        },
        shareMappingForTest: (text) async { exported = text; },
      ),
    )));
    Future<void> tapKey(String key) async {
      final finder = find.byKey(Key(key));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(page());
    await tapKey('ai-review-panel');
    await tapKey('ai-import-mapping-offline');
    expect(saves, 0);
    await tester.tap(find.text('本機保存逐字稿草稿'));
    await tester.pumpAndSettle();
    expect(saves, 1);
    expect(exported, isNull);
    expect(find.textContaining('本機來源映射草稿已保存'), findsOneWidget);
    // Recreate the panel rather than accidentally retain its previous State.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await tapKey('ai-review-panel');
    await tapKey('ai-restore-mapping-offline');
    final preview = tester.widget<SelectableText>(
      find.byKey(const Key('ai-mapping-preview'))).data!;
    expect(preview, contains('"start_ms":10000'));
    expect(preview, contains('"end_ms":11000'));
    expect(preview, contains('"original_texts":["原文"]'));
    expect(preview, contains('修正稿'));
    expect(find.text('本機保存逐字稿草稿'), findsNothing);
    await tester.tap(find.text('匯出來源映射複核稿'));
    await tester.pumpAndSettle();
    expect(exported, preview);
    expect(saves, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('v54 online mapping requires consent and rejects stale response',
      (tester) async {
    final sha = digest('source'), s = stages(1, 5000);
    final r = {0:raw(10, 11, '原文')};
    final root = Directory.systemTemp.createTempSync('mapping_consent_');
    addTearDown(() => root.deleteSync(recursive: true));
    final markerDir = Directory(root.path + Platform.pathSeparator +
        'groq_lab_mapping_submit_v1');
    final pending = Completer<LabGeminiSourceMapping>();
    LabOverlapTimelineReport? sent;
    var calls = 0;
    Widget page(String source) => MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: LabGroqAiReviewPanel(
        staged: s, sourceSha256: source, savedRawByIndex: r,
        draftDirectory: root,
        savedRawShaByIndex: hashes(r), restoreDraftForTest: (_, __) async => null,
        listModelsForTest: (_) async => ['gemini-2.5-flash'],
        testModelForTest: (_, __) async => true,
        reviewMappingForTest: (key, model, report, consent) {
          expect(key, 'test_session_key');
          expect(model, 'gemini-2.5-flash');
          expect(consent, isTrue);
          final marker = File(markerDir.path + Platform.pathSeparator + sha + '.json');
          expect(jsonDecode(marker.readAsStringSync()), {
            'schema': 'LAB_MAPPING_SUBMISSION_V1',
            'source_sha256': sha,
            'binding_sha256': report.sourceBindingSha256,
            'state': 'SUBMIT_UNKNOWN',
          });
          calls++;
          sent = report;
          return pending.future;
        },
      )),
    ));
    Future<void> tapKey(String key) async {
      final f = find.byKey(Key(key));
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(page(sha));
    await tapKey('ai-review-panel');
    final online = find.byKey(const Key('ai-run-mapping-online'));
    expect(tester.widget<FilledButton>(online).onPressed, isNull);
    final key = find.byKey(const Key('ai-api-key'));
    await tester.ensureVisible(key);
    await tester.enterText(key, 'test_session_key');
    await tester.pumpAndSettle();
    await tapKey('ai-list-models');
    await tapKey('ai-select-model');
    await tester.tap(find.text('gemini-2.5-flash').last);
    await tester.pumpAndSettle();
    await tapKey('ai-free-confirmed');
    await tapKey('ai-model-test');
    await tester.tap(find.text('明確同意'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(online).onPressed, isNotNull);
    await tapKey('ai-run-mapping-online');
    expect(find.text('明確同意 Gemini 來源映射解析'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(markerDir.existsSync(), isFalse);
    expect(tester.widget<FilledButton>(online).onPressed, isNotNull);
    await tapKey('ai-run-mapping-online');
    await tester.tap(find.text('明確同意'));
    await pumpUntilMapping(tester, () => calls == 1, 'reserved transport');
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.widget<FilledButton>(online).onPressed, isNull);
    await tester.pumpWidget(page(digest('other')));
    final report = sent!;
    pending.complete(LabGeminiSourceMapping.parse(report, jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [{'source_ids':['R001'], 'text':'修正稿'}],
    })));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-mapping-preview')), findsNothing);
    expect(find.textContaining('LAB_GEMINI_MAPPING_SOURCE_HOLD'), findsOneWidget);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  // Exercise actual consent UI with injected transport only. The existing
  // stale-response test remains unchanged; cover successful export and
  // the independent pre-send source-change boundary here.
  for (final changeBeforeSend in [false, true]) {
    testWidgets('v54 online mapping ' + (changeBeforeSend
        ? 'source changed during consent makes zero requests'
        : 'valid response previews and exports only on explicit action'),
        (tester) async {
      final sha = digest('source'), s = stages(1, 5000);
      final r = {0:raw(10, 11, '原文')};
      final root = Directory.systemTemp.createTempSync('mapping_consent_');
      addTearDown(() => root.deleteSync(recursive: true));
      final markerDir = Directory(root.path + Platform.pathSeparator +
          'groq_lab_mapping_submit_v1');
      var calls = 0;
      String? exported;
      Widget page(String source) => MaterialApp(home: Scaffold(
        body: SingleChildScrollView(child: LabGroqAiReviewPanel(
          staged: s, sourceSha256: source, savedRawByIndex: r,
          draftDirectory: root,
          savedRawShaByIndex: hashes(r),
          restoreDraftForTest: (_, __) async => null,
          listModelsForTest: (_) async => ['gemini-2.5-flash'],
          testModelForTest: (_, __) async => true,
          shareMappingForTest: (text) async { exported = text; },
          reviewMappingForTest: (key, model, report, consent) async {
            expect(key, 'test_session_key');
            expect(model, 'gemini-2.5-flash');
            expect(consent, isTrue);
            final marker = File(markerDir.path + Platform.pathSeparator + sha + '.json');
            expect(jsonDecode(marker.readAsStringSync())['state'], 'SUBMIT_UNKNOWN');
            calls++;
            return LabGeminiSourceMapping.parse(report, jsonEncode({
              'schema': LabGeminiSourceMapping.schema,
              'source_sha256': report.sourceBindingSha256,
              'segments': [{'source_ids':['R001'], 'text':'修正稿'}],
            }));
          },
        )),
      ));
      Future<void> tapKey(String key) async {
        final f = find.byKey(Key(key));
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(page(sha));
      await tapKey('ai-review-panel');
      final key = find.byKey(const Key('ai-api-key'));
      await tester.ensureVisible(key);
      await tester.enterText(key, 'test_session_key');
      await tester.pumpAndSettle();
      await tapKey('ai-list-models');
      await tapKey('ai-select-model');
      await tester.tap(find.text('gemini-2.5-flash').last);
      await tester.pumpAndSettle();
      await tapKey('ai-free-confirmed');
      await tapKey('ai-model-test');
      await tester.tap(find.text('明確同意'));
      await tester.pumpAndSettle();
      Future<void> confirmMapping() async {
        await tapKey('ai-run-mapping-online');
        expect(find.text('明確同意 Gemini 來源映射解析'), findsOneWidget);
        expect(calls, 0);
        expect(markerDir.existsSync(), isFalse);
        if (changeBeforeSend) {
          await tester.pumpWidget(page(digest('other')));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('明確同意'));
        await tester.pump();
      }
      await confirmMapping();
      if (!changeBeforeSend) {
        await pumpUntilMapping(tester, () =>
            calls == 1 &&
            find.byKey(const Key('ai-mapping-preview')).evaluate().isNotEmpty,
            'reserved transport and preview');
      }
      await tester.pumpAndSettle();
      final previewFinder = find.byKey(const Key('ai-mapping-preview'));
      if (changeBeforeSend) {
        expect(calls, 0);
        expect(markerDir.existsSync(), isFalse);
        expect(previewFinder, findsNothing);
        expect(find.textContaining('LAB_GEMINI_MAPPING_SOURCE_HOLD'),
            findsOneWidget);
        expect(exported, isNull);
      } else {
        expect(calls, 1);
        expect(find.text('Gemini 來源映射複核'), findsOneWidget);
        expect(previewFinder, findsOneWidget);
        final preview = tester.widget<SelectableText>(previewFinder).data!;
        expect(preview, contains('status=GEMINI_RESPONSE_DRAFT_NOT_HUMAN_VERIFIED'));
        expect(preview, contains('"source_ids":["R001"]'));
        expect(preview, contains('"start_ms":10000'));
        expect(preview, contains('"end_ms":11000'));
        expect(preview, contains('"original_texts":["原文"]'));
        expect(preview, contains('修正稿'));
        expect(exported, isNull);
        await tester.tap(find.text('匯出來源映射複核稿'));
        await pumpUntilMapping(tester, () => exported != null, 'explicit export');
        await tester.pumpAndSettle();
        expect(exported, preview);
        expect(tester.widget<FilledButton>(
            find.byKey(const Key('ai-run-mapping-online'))).onPressed, isNull);
        expect(calls, 1);
      }
      expect(tester.takeException(), isNull);
    });
  }

  // B01-G3: recreate the actual widget against the same on-disk
  // reservation. Inject transport only; never mock the persistent guard.
  for (final timeoutFirst in [true, false]) {
    testWidgets('B01-G3 remount rejects same-source replay after ' +
        (timeoutFirst ? 'timeout' : 'success'), (tester) async {
      final source = digest('remount source');
      final other = digest('remount other');
      final s = stages(1, 5000);
      final r = {0: raw(10, 11, '原文')};
      final root = Directory.systemTemp.createTempSync('mapping_remount_');
      addTearDown(() => root.deleteSync(recursive: true));
      final markers = Directory(root.path + Platform.pathSeparator +
          'groq_lab_mapping_submit_v1');
      File marker(String sha) => File(markers.path +
          Platform.pathSeparator + sha + '.json');
      var calls = 0;
      LabGeminiSourceMapping proposal(LabOverlapTimelineReport report) =>
          LabGeminiSourceMapping.parse(report, jsonEncode({
            'schema': LabGeminiSourceMapping.schema,
            'source_sha256': report.sourceBindingSha256,
            'segments': [{'source_ids': ['R001'], 'text': '修正稿'}],
          }));
      Widget page(String sha) => MaterialApp(home: Scaffold(
        body: SingleChildScrollView(child: LabGroqAiReviewPanel(
          staged: s, sourceSha256: sha, savedRawByIndex: r,
          savedRawShaByIndex: hashes(r), draftDirectory: root,
          restoreDraftForTest: (_, __) async => null,
          readMappingJsonForTest: () async => jsonEncode({
            'schema': LabGeminiSourceMapping.schema,
            'source_sha256': LabOverlapTimelineReport.build([
              input(sha, 0, s, r, unverifiedImportedZip: false),
            ]).sourceBindingSha256,
            'segments': [{'source_ids': ['R001'], 'text': '離線稿'}],
          }),
          listModelsForTest: (_) async => ['gemini-2.5-flash'],
          testModelForTest: (_, __) async => true,
          reviewMappingForTest: (key, model, report, consent) async {
            expect(consent, isTrue);
            expect(jsonDecode(marker(sha).readAsStringSync()), {
              'schema': 'LAB_MAPPING_SUBMISSION_V1',
              'source_sha256': sha,
              'binding_sha256': report.sourceBindingSha256,
              'state': 'SUBMIT_UNKNOWN',
            });
            calls++;
            if (timeoutFirst && calls == 1) {
              throw TimeoutException('synthetic transport timeout');
            }
            return proposal(report);
          },
        )),
      ));
      Future<void> tapKey(String name) async {
        final finder = find.byKey(Key(name));
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }
      Future<void> mount(String sha) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(page(sha));
        await tapKey('ai-review-panel');
        final key = find.byKey(const Key('ai-api-key'));
        await tester.ensureVisible(key);
        await tester.enterText(key, 'test_session_key');
        await tester.pumpAndSettle();
        await tapKey('ai-list-models');
        await tapKey('ai-select-model');
        await tester.tap(find.text('gemini-2.5-flash').last);
        await tester.pumpAndSettle();
        await tapKey('ai-free-confirmed');
        await tapKey('ai-model-test');
        await tester.tap(find.text('明確同意'));
        await tester.pumpAndSettle();
      }
      Future<void> consent() async {
        await tapKey('ai-run-mapping-online');
        expect(find.text('明確同意 Gemini 來源映射解析'), findsOneWidget);
        await tester.tap(find.text('明確同意'));
        await tester.pump();
      }
      final preview = find.byKey(const Key('ai-mapping-preview'));
      await mount(source);
      await consent();
      await pumpUntilMapping(tester, () => calls == 1 &&
          (timeoutFirst
              ? find.textContaining('Gemini 來源映射 HOLD').evaluate().isNotEmpty
              : preview.evaluate().isNotEmpty), 'first transport outcome');
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(preview, timeoutFirst ? findsNothing : findsOneWidget);
      final saved = marker(source).readAsStringSync();
      expect(saved, isNot(contains('test_session_key')));
      expect(saved, isNot(contains('原文')));
      expect(markers.listSync().length, 1);

      // New State, same source and directory, explicit fresh consent.
      await mount(source);
      await consent();
      await pumpUntilMapping(tester, () => find.textContaining(
          'LAB_AI_MAPPING_SUBMISSION_HOLD').evaluate().isNotEmpty,
          'persisted same-source replay refusal');
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(preview, findsNothing);
      expect(marker(source).readAsStringSync(), saved);
      expect(markers.listSync().length, 1);

      // Local offline import remains usable after online replay refusal.
      await tapKey('ai-import-mapping-offline');
      expect(preview, findsOneWidget);
      expect(calls, 1);
      expect(marker(source).readAsStringSync(), saved);

      // A genuinely different source is allowed after fresh consent.
      await mount(other);
      await consent();
      await pumpUntilMapping(tester, () => calls == 2 &&
          preview.evaluate().isNotEmpty, 'different-source positive control');
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(marker(source).readAsStringSync(), saved);
      expect(marker(other).existsSync(), isTrue);
      expect(markers.listSync().length, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('B01-G6 offline diagnostic is durable and isolated from transport',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('mapping_diagnostic_');
    addTearDown(() => root.deleteSync(recursive: true));
    final normal = Directory(root.path + Platform.pathSeparator +
        'groq_lab_mapping_submit_v1');
    final diagnostic = Directory(root.path + Platform.pathSeparator +
        'groq_lab_mapping_submit_diagnostic_v1');
    final normalSource = digest('existing normal source');
    final normalBinding = digest('existing normal binding');
    normal.createSync();
    final normalMarker = File(normal.path + Platform.pathSeparator +
        normalSource + '.json');
    final normalBytes = utf8.encode(jsonEncode({
      'schema': 'LAB_MAPPING_SUBMISSION_V1',
      'source_sha256': normalSource,
      'binding_sha256': normalBinding,
      'state': 'SUBMIT_UNKNOWN',
    }));
    normalMarker.writeAsBytesSync(normalBytes, flush: true);
    var calls = 0;
    Widget page() => MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: LabGroqAiReviewPanel(
        staged: const [], sourceSha256: digest('unused real source'),
        savedRawByIndex: const {}, savedRawShaByIndex: const {},
        draftDirectory: root,
        listModelsForTest: (_) async { calls++; return []; },
        testModelForTest: (_, __) async { calls++; return false; },
        reviewMappingForTest: (_, __, ___, ____) async {
          calls++;
          throw StateError('unexpected transport');
        },
      ),
    )));
    Future<void> tapKey(String name) async {
      final finder = find.byKey(Key(name));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    Future<void> mount() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.pumpWidget(page());
      await tapKey('ai-review-panel');
    }
    String status() => tester.widget<Text>(
        find.byKey(const Key('ai-mapping-diagnostic-status'))).data!;
    String source(String label) => digest('LAB_MAPPING_DIAGNOSTIC_SOURCE_V1_' + label);
    String binding(String label) => digest('LAB_MAPPING_DIAGNOSTIC_BINDING_V1_' + label);
    File marker(String label) => File(diagnostic.path + Platform.pathSeparator +
        source(label) + '.json');
    Future<void> run(String label, bool allowed, String expected) async {
      await tapKey('ai-mapping-diagnostic-' + label.toLowerCase());
      expect(find.text('離線防重送驗證（不連線）'), findsOneWidget);
      await tester.tap(find.text(allowed ? '明確同意' : '取消'));
      await pumpUntilMapping(tester, () => status().startsWith(label + '：' + expected),
          'diagnostic ' + label + ' ' + expected);
      await tester.pumpAndSettle();
    }
    await mount();
    await run('A', false, '已取消');
    expect(diagnostic.existsSync(), isFalse);
    await run('A', true, 'RESERVED');
    final a = marker('A').readAsStringSync();
    expect(jsonDecode(a), {
      'schema': 'LAB_MAPPING_SUBMISSION_V1',
      'source_sha256': source('A'),
      'binding_sha256': binding('A'),
      'state': 'SUBMIT_UNKNOWN',
    });
    expect(diagnostic.listSync().length, 1);
    await run('A', true, 'HOLD');
    expect(marker('A').readAsStringSync(), a);
    await mount();
    await run('A', true, 'HOLD');
    expect(marker('A').readAsStringSync(), a);
    expect(diagnostic.listSync().length, 1);
    await run('B', true, 'RESERVED');
    expect(jsonDecode(marker('B').readAsStringSync()), {
      'schema': 'LAB_MAPPING_SUBMISSION_V1',
      'source_sha256': source('B'),
      'binding_sha256': binding('B'),
      'state': 'SUBMIT_UNKNOWN',
    });
    expect(diagnostic.listSync().length, 2);
    expect(marker('A').readAsStringSync(), a);
    expect(normal.listSync().length, 1);
    expect(normalMarker.readAsBytesSync(), normalBytes);
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('v54 offline mapping validates and exports local times and Raw text',
      (tester) async {
    final sha = digest('source'), s = stages(1, 5000);
    final r = {0:raw(10, 11, '原文')};
    // Match the panel's saved local receipts; the provenance label is hashed.
    final report = LabOverlapTimelineReport.build([
      input(sha, 0, s, r, unverifiedImportedZip: false),
    ]);
    expect(report.text, contains('SHA_VERIFIED_LOCAL_RECEIPTS'));
    expect(report.sourceBindingSha256, isNot(
      LabOverlapTimelineReport.build([input(sha, 0, s, r)]).sourceBindingSha256));
    String? exported;
    var response = jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [{'source_ids':['R001'], 'text':'修正稿'}],
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: LabGroqAiReviewPanel(
        staged: s, sourceSha256: sha, savedRawByIndex: r,
        savedRawShaByIndex: hashes(r), restoreDraftForTest: (_, __) async => null,
        readMappingJsonForTest: () async => response,
        shareMappingForTest: (text) async { exported = text; },
      )),
    )));
    await tester.tap(find.byKey(const Key('ai-review-panel')));
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('ai-import-mapping-offline'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final previewFinder = find.byKey(const Key('ai-mapping-preview'));
    expect(previewFinder, findsOneWidget);
    final preview = tester.widget<SelectableText>(previewFinder).data!;
    expect(preview, contains('"start_ms":10000'));
    expect(preview, contains('"end_ms":11000'));
    expect(preview, contains('"original_texts":["原文"]'));
    expect(preview, contains('修正稿'));
    await tester.tap(find.text('匯出來源映射複核稿'));
    await tester.pumpAndSettle();
    expect(exported, preview);
    expect(find.textContaining('離線來源映射 PASS'), findsOneWidget);
    response = '{';
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-mapping-preview')), findsNothing);
    expect(find.textContaining('LAB_GEMINI_MAPPING_JSON_HOLD'), findsOneWidget);
    expect(exported, preview);
    expect(tester.takeException(), isNull);
  });

  testWidgets('v54 changing source during picker rejects stale response',
      (tester) async {
    final sha = digest('source'), s = stages(1, 5000);
    final r = {0:raw(10, 11, '原文')};
    // Match the panel's saved local receipts; the provenance label is hashed.
    final report = LabOverlapTimelineReport.build([
      input(sha, 0, s, r, unverifiedImportedZip: false),
    ]);
    expect(report.text, contains('SHA_VERIFIED_LOCAL_RECEIPTS'));
    expect(report.sourceBindingSha256, isNot(
      LabOverlapTimelineReport.build([input(sha, 0, s, r)]).sourceBindingSha256));
    final pending = Completer<String?>();
    Widget page(String source) => MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: LabGroqAiReviewPanel(
        staged: s, sourceSha256: source, savedRawByIndex: r,
        savedRawShaByIndex: hashes(r), restoreDraftForTest: (_, __) async => null,
        readMappingJsonForTest: () => pending.future,
      )),
    ));
    await tester.pumpWidget(page(sha));
    await tester.tap(find.byKey(const Key('ai-review-panel')));
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('ai-import-mapping-offline'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pumpWidget(page(digest('other')));
    pending.complete(jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [{'source_ids':['R001'], 'text':'原文'}],
    }));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-mapping-preview')), findsNothing);
    expect(find.textContaining('LAB_GEMINI_MAPPING_SOURCE_HOLD'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('v54 ordered ID mapping preserves source time and pair provenance', () {
    final sha = digest('source'), s = stages(2, 5000);
    final p = input(sha, 0, s, {
      0: jsonEncode({'text':'重複', 'segments':[
        {'start':10, 'end':11, 'text':'重複'},
        {'start':59, 'end':59.8, 'text':'重複'}]}),
      1: raw(4, 4.8, '重複'),
    });
    final report = LabOverlapTimelineReport.build([p]);
    final request = jsonDecode(LabGeminiSourceMapping.requestJson(report)) as Map;
    expect((request['sources'] as List).map((s) => s['id']), ['R001', 'R002']);
    final result = LabGeminiSourceMapping.parse(report, jsonEncode({
      'schema': LabGeminiSourceMapping.schema,
      'source_sha256': report.sourceBindingSha256,
      'segments': [
        {'source_ids':['R001'], 'text':'重複'},
        {'source_ids':['R002'], 'text':'重複'},
      ],
    }));
    expect(result.rows.map((r) => r.startMs), [10000, 59000]);
    expect(result.rows.map((r) => r.endMs), [11000, 59800]);
    expect(report.resolution.original.length, 3);
    expect(report.resolution.pairs.single.contextCandidateIndex, 2);
    expect(() => result.rows.clear(), throwsUnsupportedError);
    expect(() => report.resolution.original.clear(), throwsUnsupportedError);
  });

  test('v54 fail-closed JSON, binding, coverage, clocks and unresolved evidence', () {
    final s = stages(2, 5000), sha = digest('source');
    final report = LabOverlapTimelineReport.build([input(sha, 0, s, {
      0:raw(58, 59, '原始'), 1:raw(3, 4, '不同'),
    })]);
    Map<String,Object?> response(List<Object?> rows, {String? binding}) => {
      'schema':LabGeminiSourceMapping.schema,
      'source_sha256':binding ?? report.sourceBindingSha256,
      'segments':rows,
    };
    final a = {'source_ids':['R001'], 'text':'原始'};
    final b = {'source_ids':['R002'], 'text':'不同'};
    final valid = response([a,b]);
    expect(LabGeminiSourceMapping.parse(report, jsonEncode(valid)).rows.length, 2);
    for (final bad in [
      response([a]),
      response([a,a]),
      response([b,a]),
      response([a,{'source_ids':['R999'],'text':'不同'}]),
      response([a,b], binding:digest('other')),
      response([a,{...b, 'start_ms':123}]),
      response([a,{...b, 'text':'AI 修改'}]),
      response([{'source_ids':['R001','R002'],'text':'合併'}]),
    ]) {
      expect(() => LabGeminiSourceMapping.parse(report, jsonEncode(bad)), throwsStateError);
    }
    expect(() => LabGeminiSourceMapping.parse(report, '{'), throwsStateError);
    final other = LabOverlapTimelineReport.build([input(digest('other'), 0, s, {
      0:raw(58, 59, '原始'), 1:raw(3, 4, '不同'),
    })]);
    expect(() => LabGeminiSourceMapping.parse(other, jsonEncode(valid)), throwsStateError);
  });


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
