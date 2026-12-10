import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:groq_stt_lab/lab_debug_log.dart';

Map<String,Object?> _readback()=> {
  'parts':1,'frames':640000,'tail_bytes_uncommitted':0,
  'tail_state':'LOCAL_TAIL_NONE_OBSERVED_NOT_VERIFIED','tail_wav_bytes':0,
  'pts_count':3,'pts_receipt_version':2,'pts_bounded_pair_frames':639682,
  'pts_unknown_frames':318,'pts_outside_committed_samples':0,
  'pts_committed_boundaries':0,'prefix_matched':1,'prefix_missing':0,
  'readback_status':'completed','pts_state':'HARDWARE_PTS_OBSERVED_NOT_GAP_FREE',
  'pts_provenance':'LOCAL_SESSION_RECORDER_BOUND_NOT_ATTESTED',
  'pts_endpoint_state':'ENDPOINT_BOUNDED_NOT_GAP_FREE',
  'manifest_state':'LOCAL_MANIFEST_MATCH_NOT_ATTESTED',
  'prefix_state':'LOCAL_PREFIX_MATCH_NOT_ATTESTED','pts_continuity':'NOT_VERIFIED',
  'cross_hour_hardware_observed':false,
};

void main() {
  test('corrupt historical report cannot block fresh verified report or leak old content',() async {
    final dir=await Directory.systemTemp.createTemp('lab_d_corrupt_prior_');
    addTearDown(()=>dir.delete(recursive:true));
    final j=LabDebugJournal(supportDirectory:() async=>dir);
    final file=File('${dir.path}/gate_d_full_report_v1.json');
    await file.writeAsString('{"body":"private corrupt payload","sha256":"bad"}');
    const report='最新真實錄音磁碟 Session 12345678-1234-1234-1234-123456789abc；全程連續性 NOT_VERIFIED。';
    final next=await j.retainDPreviewEvidence(report);
    expect(next,startsWith(report));
    expect(next,contains('先前歷史報告：HOLD_NOT_VERIFIED'));
    expect(next,isNot(contains('private corrupt payload')));
    await j.saveDReport(next);
    expect((await j.loadDReport())!['report'],next);
    expect(await j.exportSnapshot(fullReport:true),contains(next));
    expect(await j.exportSnapshot(),isNot(contains('private corrupt payload')));
  });
  test('failed full report storage does not replace unrelated file or report success',() async {
    final dir=await Directory.systemTemp.createTemp('lab_d_full_report_io_');
    addTearDown(()=>dir.delete(recursive:true));
    final bad=File('${dir.path}/not_directory');
    await bad.writeAsString('unchanged');
    final j=LabDebugJournal(supportDirectory:() async=>Directory(bad.path));
    const report='最新真實錄音磁碟 Session 12345678-1234-1234-1234-123456789abc；全程連續性 NOT_VERIFIED。';
    await expectLater(j.saveDReport(report),throwsA(isA<FileSystemException>()));
    expect(await bad.readAsString(),'unchanged');
    expect(await j.exportSnapshot(fullReport:true),isNot(contains(report)));
  });
  test('repeat readback retains timestamped playback only for identical session and verified Part bytes',() async {
    final dir=await Directory.systemTemp.createTemp('lab_d_preview_history_');
    addTearDown(()=>dir.delete(recursive:true));
    final j=LabDebugJournal(supportDirectory:() async=>dir);
    final hash=List.filled(64,'a').join();
    final report='最新真實錄音磁碟 Session 12345678-1234-1234-1234-123456789abc；'
      '全程連續性 NOT_VERIFIED。Part 1：0–640000 樣本；1280044 B；完整 SHA256 $hash；原始 PCM 位元組一致';
    const receipt='預聽紀錄 2026-12-01T00:00:01.000Z（歷史播放，非重新驗證）：Part 1 預聽：920 ms；已停止。實際聽感須由使用者確認。';
    await j.saveDReport('$report\n$receipt');
    final reopened=LabDebugJournal(supportDirectory:() async=>dir);
    expect(await reopened.retainDPreviewEvidence(report),'$report\n$receipt');
    final other=report.replaceFirst('12345678-','87654321-');
    expect(await reopened.retainDPreviewEvidence(other),other);
    final changed=report.replaceFirst(hash,List.filled(64,'b').join());
    expect(await reopened.retainDPreviewEvidence(changed),changed);
    final next=await reopened.retainDPreviewEvidence(report);
    await reopened.saveDReport(next);
    expect(await reopened.retainDPreviewEvidence(report),next);
    expect(await reopened.exportSnapshot(fullReport:true),contains(receipt));
  });
  test('resource row validation rejects invalid values, chronology and false terminal claim',(){
    const start='START ELAPSED_MS=0 FRAMES=0 PARTS=0 BATTERY_PCT=90 CHARGING=0 FREE_BYTES=2000000000 PSS_KIB=12345';
    const periodic='PERIODIC ELAPSED_MS=60000 FRAMES=960000 PARTS=0 BATTERY_PCT=89 CHARGING=0 FREE_BYTES=1998000000 PSS_KIB=15000';
    const recovery='RECOVERY_BOOT_CLOCK ELAPSED_MS=123456 FRAMES=0 PARTS=0 BATTERY_PCT=-1 CHARGING=-1 FREE_BYTES=-1 PSS_KIB=-1';
    const footer='UNKNOWN_VALUE=-1; RECOVERY_FRAMES_AND_PARTS_NOT_MEASURED';
    const text='RESOURCE_HISTORY_LAST_PERSISTED_NOT_TERMINAL\n$start\n$periodic\n$recovery\n$footer';
    const hold='RESOURCE_HISTORY_HOLD_NOT_VERIFIED';
    expect(LabDebugJournal.validatedDResources(text),text);
    expect(LabDebugJournal.validatedDResources(text.replaceFirst('BATTERY_PCT=89','BATTERY_PCT=101')),hold);
    expect(LabDebugJournal.validatedDResources(text.replaceFirst('PSS_KIB=15000','PSS_KIB=-2')),hold);
    expect(LabDebugJournal.validatedDResources(text.replaceFirst('ELAPSED_MS=60000','ELAPSED_MS=0').replaceFirst('FRAMES=0','FRAMES=1000000')),hold);
    expect(LabDebugJournal.validatedDResources(text.replaceFirst('LAST_PERSISTED_NOT_TERMINAL','CAPTURE_EXIT_OBSERVED')),hold);
    expect(LabDebugJournal.validatedDResources(text.replaceFirst('PERIODIC','START')),hold);
    expect(LabDebugJournal.validatedDResources('RESOURCE_HISTORY_ABSENT_NOT_VERIFIED\n$recovery\n$footer'),contains('ABSENT_NOT_VERIFIED'));
    expect(LabDebugJournal.validatedDResources(null),hold);
  });
  test('complete report survives restart and event overflow; explicit full export only',() async{
    final dir=await Directory.systemTemp.createTemp('lab_d_report_');
    addTearDown(()=>dir.delete(recursive:true));
    final journal=LabDebugJournal(supportDirectory:() async=>dir);
    final hash=List.filled(64,'a').join();
    const session='12345678-1234-1234-1234-123456789abc';
    final report='最新真實錄音磁碟 Session $session；全程連續性 NOT_VERIFIED。'
      'Part 1 SHA256 $hash；PTS 318–80638；邊界 57600000；'
      'Part 3 未提交尾段 SHA256 $hash；資源取樣 START PSS_KIB=123';
    await journal.saveDReport(report);
    for(var i=0;i<400;i++){journal.record('TEST_EVENT',{'index':i});}
    final reopened=LabDebugJournal(supportDirectory:() async=>dir);
    expect((await reopened.loadDReport())!['report'],report);
    final full=await reopened.exportSnapshot(fullReport:true);
    expect(full,contains(report));
    expect(full,await reopened.exportSnapshot(fullReport:true));
    final safe=await reopened.exportSnapshot();
    expect(safe,contains('PTS 318–80638'));
    expect(safe,isNot(contains(hash)));
    expect(safe,isNot(contains(session)));
    await expectLater(journal.saveDReport(report+List.filled(270000,'x').join()),throwsStateError);
    expect((await reopened.loadDReport())!['report'],report);
    final file=File('${dir.path}/gate_d_full_report_v1.json');
    await file.writeAsString('{}');
    expect(await reopened.exportSnapshot(fullReport:true),contains('gate_d_full_report=HOLD_NOT_VERIFIED'));
  });
  test('full report and aggregate must not imply the same observation when writes differ',() async{
    final dir=await Directory.systemTemp.createTemp('lab_d_binding_');
    addTearDown(()=>dir.delete(recursive:true));
    final j=LabDebugJournal(supportDirectory:() async=>dir);
    const report='最新真實錄音磁碟 Session 12345678-1234-1234-1234-123456789abc；全程連續性 NOT_VERIFIED。';
    const a='2026-12-01T00:00:00.000Z', b='2026-12-01T00:00:01.000Z';
    await j.saveDReport(report,observedAt:a);
    expect(await j.exportSnapshot(fullReport:true),contains('report_summary_binding=SEPARATE_OR_MISSING_NOT_VERIFIED'));
    await j.recordDReadback(_readback(),observedAt:a);
    expect(await j.exportSnapshot(fullReport:true),contains('report_summary_binding=SAME_OBSERVATION_TIMESTAMP'));
    await j.saveDReport(report,observedAt:b);
    expect(await j.exportSnapshot(fullReport:true),contains('report_summary_binding=SEPARATE_OR_MISSING_NOT_VERIFIED'));
  });
  test('Gate D history persists across journal instances without fresh proof', () async {
    final dir=await Directory.systemTemp.createTemp('lab_d_log_test_');
    addTearDown(()=>dir.delete(recursive:true));
    final writer=LabDebugJournal(supportDirectory:() async=>dir);
    expect(await writer.exportSnapshot(),contains('ABSENT_NOT_VERIFIED'));
    await writer.recordDReadback(_readback());
    final reopened=LabDebugJournal(supportDirectory:() async=>dir);
    final text=await reopened.exportSnapshot();
    expect(text,contains('gate_d_readback_history=HISTORICAL_NOT_REVALIDATED'));
    expect(text,contains('LAB_D_LONG_HISTORICAL_READBACK'));
    expect(text,contains('prefix_matched=1'));
    expect(text,contains('pts_unknown_frames=318'));
    expect(text,isNot(contains('LAB_D_LONG_READBACK_OK')));
    expect(text,await reopened.exportSnapshot());
    final saved=File('${dir.path}/gate_d_readback_v1.json');
    final bytes=await saved.readAsBytes();
    await expectLater(writer.recordDReadback({..._readback(),'session':'private-id'}),throwsStateError);
    await expectLater(writer.recordDReadback({..._readback(),'pts_state':'secret-token'}),throwsStateError);
    await expectLater(writer.recordDReadback({..._readback(),'prefix_missing':1}),throwsStateError);
    expect(await saved.readAsBytes(),bytes);
    expect(await reopened.exportSnapshot(),text);
    await saved.writeAsString('{"session":"private-id","sha":"private-hash"}');
    final bad=await reopened.exportSnapshot();
    expect(bad,contains('gate_d_readback_history=HOLD_NOT_VERIFIED'));
    expect(bad,isNot(contains('private-id')));
    expect(bad,isNot(contains('private-hash')));
    expect(bad,isNot(contains('LAB_D_LONG_HISTORICAL_READBACK')));
  });

  test('checksum rejects valid-shaped changed summary and legacy evidence without rewriting either',() async {
    final dir=await Directory.systemTemp.createTemp('lab_d_summary_integrity_');
    addTearDown(()=>dir.delete(recursive:true));
    final writer=LabDebugJournal(supportDirectory:() async=>dir);
    const stamp='2026-12-01T00:00:00.000Z';
    await writer.recordDReadback(_readback(),observedAt:stamp);
    final file=File('${dir.path}/gate_d_readback_v1.json');
    final original=await file.readAsString();
    final reopened=LabDebugJournal(supportDirectory:() async=>dir);
    final clean=await reopened.exportSnapshot();
    expect(clean,contains('gate_d_readback_history=HISTORICAL_NOT_REVALIDATED'));
    expect(clean,contains('cross_hour_hardware_observed=false'));
    final envelope=jsonDecode(original) as Map<String,dynamic>;
    final body=envelope['body'] as String;
    final changed=body.replaceFirst('"cross_hour_hardware_observed":false',
        '"cross_hour_hardware_observed":true');
    expect(changed,isNot(body));
    final tampered=jsonEncode({...envelope,'body':changed});
    await file.writeAsString(tampered);
    final held=await reopened.exportSnapshot();
    expect(held,contains('gate_d_readback_history=HOLD_NOT_VERIFIED'));
    expect(held,isNot(contains('LAB_D_LONG_HISTORICAL_READBACK')));
    expect(await file.readAsString(),tampered);
    final legacy=jsonEncode({...(jsonDecode(body) as Map<String,dynamic>),'schema':1});
    await file.writeAsString(legacy);
    expect(await reopened.exportSnapshot(),contains('gate_d_readback_history=HOLD_NOT_VERIFIED'));
    expect(await file.readAsString(),legacy);
    // Only a fresh explicit verified readback may replace historical evidence.
    await writer.recordDReadback(_readback(),observedAt:stamp);
    expect(await file.readAsString(),original);
    expect(await reopened.exportSnapshot(),clean);
    await expectLater(writer.recordDReadback(_readback(),observedAt:'2026-12-01T00:00:00'),
        throwsStateError);
    expect(await file.readAsString(),original);
  });

  test('interrupted tail summary preserves only counts and explicitly uncommitted status',() async {
    final dir=await Directory.systemTemp.createTemp('lab_d_tail_log_');
    addTearDown(()=>dir.delete(recursive:true));
    final journal=LabDebugJournal(supportDirectory:() async=>dir);
    final data={..._readback(),'parts':0,'frames':0,'tail_bytes_uncommitted':641,
      'tail_wav_bytes':0,'tail_state':'LOCAL_TAIL_RAW_OBSERVED_NOT_COMMITTED',
      'pts_bounded_pair_frames':0,'pts_unknown_frames':0,'pts_outside_committed_samples':3,
      'prefix_matched':0,'prefix_missing':0,'prefix_state':'LOCAL_PREFIX_EMPTY_NOT_VERIFIED',
      'manifest_state':'LOCAL_MANIFEST_UNSEALED_NOT_VERIFIED','readback_status':'uncommitted',
      'pts_endpoint_state':'ENDPOINT_NOT_VERIFIED'};
    await journal.recordDReadback(data);
    final text=await LabDebugJournal(supportDirectory:() async=>dir).exportSnapshot();
    expect(text,contains('tail_state=LOCAL_TAIL_RAW_OBSERVED_NOT_COMMITTED'));
    expect(text,contains('tail_bytes_uncommitted=641'));
    expect(text,contains('frames=0'));
    await expectLater(journal.recordDReadback({...data,'raw_sha256':'private-hash'}),throwsStateError);
    await expectLater(journal.recordDReadback({...data,'tail_state':'LOCAL_TAIL_NONE_OBSERVED_NOT_VERIFIED'}),throwsStateError);
    await expectLater(journal.recordDReadback({...data,'tail_wav_bytes':4}),throwsStateError);
  });

  test('Gate D failed storage cannot report a newly saved readback',() async {
    final dir=await Directory.systemTemp.createTemp('lab_d_log_fail_');
    addTearDown(()=>dir.delete(recursive:true));
    final bad=File('${dir.path}/not_a_directory');
    await bad.writeAsString('keep');
    final journal=LabDebugJournal(supportDirectory:() async=>Directory(bad.path));
    await expectLater(journal.recordDReadback(_readback()),throwsA(isA<FileSystemException>()));
    expect(journal.snapshot(),isNot(contains('LAB_D_LONG_READBACK_OK')));
    expect(await bad.readAsString(),'keep');
  });

  test('exported filename is derived from actual APK identity', () {
    expect(LabBuildInfo.exportNameStem, 'groq_lab_v0_4_53_build58');
  });

  test('exported diagnostic is versioned, bounded and never includes paths', () {
    final journal = LabDebugJournal();
    journal.record('SOURCE_PROBE_OK',
        {'kind': 'aacM4a', 'bytes': 10240, 'path': '/secret/owner.wav'});
    journal.record('SOURCE_PROBE_HOLD',
        {'code': 'LAB_AUDIO_UNSUPPORTED_CODEC', 'token': 'Bearer secret'});
    final text = journal.snapshot();
    expect(text, contains('build_version=0.4.53+58'));
    expect(text, contains('source_commit='));
    expect(text, contains('app_id=com.example.meeting_recorder.public_lab_v58.groq_stt_lab'));
    expect(text, contains('SOURCE_PROBE_OK'));
    expect(text, contains('code=LAB_AUDIO_UNSUPPORTED_CODEC'));
    expect(text, contains('path=REDACTED'));
    expect(text, contains('token=REDACTED'));
    expect(text, isNot(contains('owner.wav')));
    expect(text, isNot(contains('Bearer secret')));
  });

  test('native PCM timing counters remain numeric, no raw path or audio', () {
    final journal = LabDebugJournal();
    journal.record('STAGE_PCM_WINDOW_METRICS', {
      'expected_frames': 240000,
      'decoded_frames': 239850,
      'first_pts_us': 23000,
      'last_pts_us': 14990000,
      'window_start_us': 0,
      'window_end_us': 15000000,
      'source_duration_us': 15000000,
      'leading_pts_limit_us': 66000,
      'source_sample_rate_hz': 16000,
      'raw_audio': '/storage/private/owner.wav',
    });
    final text = journal.snapshot();
    expect(text, contains('expected_frames=240000'));
    expect(text, contains('first_pts_us=23000'));
    expect(text, contains('leading_pts_limit_us=66000'));
    expect(text, contains('source_sample_rate_hz=16000'));
    expect(text, contains('raw_audio=REDACTED'));
    expect(text, isNot(contains('owner.wav')));
  });

  test('journal never grows beyond bounded event budget', () {
    final journal = LabDebugJournal();
    for (var i = 0; i < 410; i++) {
      journal.record('STAGE_CHUNK_OK', {'index': i});
    }
    final text = journal.snapshot();
    expect(text, contains('event_count=350'));
    expect(text, isNot(contains('index=0\n')));
    expect(text, contains('index=409'));
  });

  test('failure normalization hides private paths and raw exceptions', () {
    expect(LabDebugJournal.failureCode(
        StateError('SOURCE_IN_CACHE')), 'SOURCE_IN_CACHE');
    expect(LabDebugJournal.failureCode(
        FormatException('NOT_RIFF_WAVE')), 'NOT_RIFF_WAVE');
    expect(LabDebugJournal.failureCode(
        Exception('/storage/private/owner.wav')), 'UNEXPECTED_OPERATION_HOLD');
  });
}
