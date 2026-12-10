import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';

import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

/// Stable build identity shown to Owner and embedded in every exported log.
final class LabBuildInfo {
  const LabBuildInfo._();
  static const versionName = '0.4.53';
  static const versionCode = 58;
  static const applicationId = 'com.example.meeting_recorder.public_lab_v58.groq_stt_lab';
  static const sourceSha = String.fromEnvironment('LAB_BUILD_SHA', defaultValue: 'UNPINNED_LOCAL');
  static String get exportNameStem =>
      'groq_lab_v' + versionName.replaceAll('.', '_') +
      '_build' + versionCode.toString();

  static String get display => 'v$versionName+$versionCode / ${sourceSha.length > 12 ? sourceSha.substring(0, 12) : sourceSha}';
}

/// Bounded local-only structured event journal; no raw paths, transcript, key,
/// full source filename or provider response may enter exported diagnostics.
final class LabDebugJournal {
  LabDebugJournal({Future<Directory> Function()? supportDirectory})
      : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _supportDirectory;
  final List<String> _events = <String>[];
  // The aggregate summary is a separate diagnostic snapshot. Full report
  // identifiers are confined to app-private storage and explicit full export.
  static const _readbackName = 'gate_d_readback_v1.json';
  static const _numberFields = <String,int>{
    'parts':3,'frames':144000000,'tail_bytes_uncommitted':115200000,
    'tail_wav_bytes':115200044,
    'pts_count':48,'pts_receipt_version':2,'pts_bounded_pair_frames':144000000,
    'pts_unknown_frames':144000000,'pts_outside_committed_samples':48,
    'pts_committed_boundaries':2,'prefix_matched':3,'prefix_missing':3,
  };
  static const _enumFields = <String,Set<String>>{
    'readback_status':{'completed','interrupted','uncommitted'},
    'tail_state':{'LOCAL_TAIL_NONE_OBSERVED_NOT_VERIFIED','LOCAL_TAIL_RAW_OBSERVED_NOT_COMMITTED',
      'LOCAL_TAIL_RAW_WAV_OBSERVED_NOT_COMMITTED'},
    'pts_state':{'NOT_VERIFIED','HARDWARE_PTS_OBSERVED_NOT_GAP_FREE',
      'LAB_D_LONG_PTS_RESET_OR_STALL_HOLD','LAB_D_LONG_PTS_UNALIGNED_HOLD','LAB_D_LONG_PTS_TIMEBASE_HOLD'},
    'pts_provenance':{'NOT_VERIFIED','LOCAL_SESSION_RECORDER_BOUND_NOT_ATTESTED'},
    'pts_endpoint_state':{'ENDPOINT_BOUNDED_NOT_GAP_FREE','ENDPOINT_OBSERVED_NOT_VERIFIED','ENDPOINT_NOT_VERIFIED'},
    'manifest_state':{'LOCAL_MANIFEST_ABSENT_NOT_VERIFIED','LOCAL_MANIFEST_UNSEALED_NOT_VERIFIED',
      'LOCAL_MANIFEST_MISSING_NOT_VERIFIED','LOCAL_MANIFEST_MATCH_NOT_ATTESTED'},
    'prefix_state':{'LOCAL_PREFIX_EMPTY_NOT_VERIFIED','LOCAL_PREFIX_MATCH_NOT_ATTESTED','LOCAL_PREFIX_MISSING_NOT_VERIFIED'},
    'pts_continuity':{'NOT_VERIFIED'},
  };
  static Map<String,Object?> _validatedReadback(Map<String,Object?> data) {
    const code='LAB_D_LOG_EVIDENCE_HOLD';
    final expected={..._numberFields.keys,..._enumFields.keys,'cross_hour_hardware_observed'};
    if(data.length!=expected.length||!expected.every(data.containsKey))throw StateError(code);
    for(final e in _numberFields.entries){
      final v=data[e.key];
      if(v is! int||v<0||v>e.value)throw StateError(code);
    }
    for(final e in _enumFields.entries){
      if(!e.value.contains(data[e.key]))throw StateError(code);
    }
    int n(String key)=>data[key] as int;
    final parts=n('parts'),count=n('pts_count'),missing=n('prefix_missing');
    final status=data['readback_status'];
    if(data['cross_hour_hardware_observed'] is! bool||
       n('pts_bounded_pair_frames')+n('pts_unknown_frames')!=n('frames')||
       n('prefix_matched')+missing!=parts||
       n('pts_committed_boundaries')!=(parts==0?0:parts-1)||
       n('pts_outside_committed_samples')>count||
       (count==0?n('pts_receipt_version')!=0:n('pts_receipt_version')==0)||
       (parts==0)!=(n('frames')==0)||
       (status=='completed'&&(parts==0||n('tail_bytes_uncommitted')!=0||n('pts_outside_committed_samples')!=0))||
       (status=='uncommitted'&&parts!=0)||
       (data['tail_state']=='LOCAL_TAIL_NONE_OBSERVED_NOT_VERIFIED'&&
         (n('tail_bytes_uncommitted')!=0||n('tail_wav_bytes')!=0))||
       (data['tail_state']!='LOCAL_TAIL_RAW_WAV_OBSERVED_NOT_COMMITTED'&&n('tail_wav_bytes')!=0)||
       ((status=='completed'||parts==3)&&data['tail_state']!='LOCAL_TAIL_NONE_OBSERVED_NOT_VERIFIED')||
       (status!='completed'&&data['manifest_state']=='LOCAL_MANIFEST_MATCH_NOT_ATTESTED')||
       data['prefix_state']!=(parts==0?'LOCAL_PREFIX_EMPTY_NOT_VERIFIED':
         missing==0?'LOCAL_PREFIX_MATCH_NOT_ATTESTED':'LOCAL_PREFIX_MISSING_NOT_VERIFIED')){
      throw StateError(code);
    }
    return {for(final key in expected)key:data[key]};
  }
  Future<File> _readbackFile() async {
    final root=await _supportDirectory();
    return File('${root.path}${Platform.pathSeparator}$_readbackName');
  }
  /// A verified UI readback is the only writer. Flush a private temporary file
  /// and rename in the same directory; a failed write never reports saved.
  Future<void> recordDReadback(Map<String,Object?> data,{String? observedAt}) async {
    final checked=_validatedReadback(data);
    final target=await _readbackFile();
    final root=target.parent;
    await root.create(recursive:true);
    final temp=await root.createTemp('gate_d_readback_write_');
    try{
      final draft=File('${temp.path}${Platform.pathSeparator}evidence.json');
      // Bind the complete summary to its checksum before publication. A
      // valid-looking but changed count or flag must not become evidence.
      final stamp=observedAt??DateTime.now().toUtc().toIso8601String();
      final parsed=DateTime.parse(stamp);
      if(!parsed.isUtc||parsed.toIso8601String()!=stamp)
        throw StateError('LAB_D_LOG_EVIDENCE_HOLD');
      final body=jsonEncode({
        'schema':2,'build':LabBuildInfo.display,
        'source_commit':LabBuildInfo.sourceSha,
        'observed_at':stamp,
        'data':checked,
      });
      final payload=jsonEncode({
        'body':body,'sha256':sha256.convert(utf8.encode(body)).toString(),
      });
      final targetType=await FileSystemEntity.type(target.path,followLinks:false);
      if(targetType!=FileSystemEntityType.notFound&&targetType!=FileSystemEntityType.file)
        throw StateError('LAB_D_LOG_WRITE_HOLD');
      await draft.writeAsString(payload,encoding:utf8,flush:true);
      if(await draft.readAsString(encoding:utf8)!=payload)
        throw StateError('LAB_D_LOG_WRITE_HOLD');
      await draft.rename(target.path);
      if(await target.readAsString(encoding:utf8)!=payload)throw StateError('LAB_D_LOG_WRITE_HOLD');
    }finally{
      // Only the temporary directory created by this operation is removed.
      await temp.delete(recursive:true);
    }
    record('LAB_D_LONG_READBACK_OK',checked);
  }

  /// Export historical evidence separately; never emit a new READBACK_OK for
  /// an old result and never infer that it belongs to the currently latest recording.
  Future<List<String>> _historicalReadback() async {
    try{
      final file=await _readbackFile();
      final type=await FileSystemEntity.type(file.path,followLinks:false);
      if(type==FileSystemEntityType.notFound)return ['gate_d_readback_history=ABSENT_NOT_VERIFIED'];
      if(type!=FileSystemEntityType.file||await file.length()>8192)throw StateError('LAB_D_LOG_EVIDENCE_HOLD');
      final envelope=jsonDecode(await file.readAsString(encoding:utf8));
      // Legacy/unchecksummed or damaged summaries remain on disk but are
      // never exported as verified historical observations.
      if(envelope is! Map<String,dynamic>||envelope.length!=2||
         envelope['body'] is! String||
         envelope['sha256']!=sha256.convert(utf8.encode(envelope['body'] as String)).toString())
        throw StateError('LAB_D_LOG_EVIDENCE_HOLD');
      final raw=jsonDecode(envelope['body'] as String);
      if(raw is! Map<String,dynamic>||raw.length!=5||raw['schema']!=2||
         raw['build']!=LabBuildInfo.display||raw['source_commit']!=LabBuildInfo.sourceSha||
         raw['observed_at'] is! String||raw['data'] is! Map<String,dynamic>){
        throw StateError('LAB_D_LOG_EVIDENCE_HOLD');
      }
      final stamp=DateTime.parse(raw['observed_at'] as String);
      if(!stamp.isUtc||stamp.toIso8601String()!=raw['observed_at'])throw StateError('LAB_D_LOG_EVIDENCE_HOLD');
      final checked=_validatedReadback(Map<String,Object?>.from(raw['data'] as Map));
      final keys=checked.keys.toList()..sort();
      return ['gate_d_readback_history=HISTORICAL_NOT_REVALIDATED',
        '${stamp.toIso8601String()} LAB_D_LONG_HISTORICAL_READBACK ${keys.map((k)=>'$k=${checked[k]}').join(' ')}'];
    }catch(_){
      return ['gate_d_readback_history=HOLD_NOT_VERIFIED'];
    }
  }
  // Store the exact validated report rendered by the panel, separately from
  // the bounded event journal. Full identifiers require explicit export.
  static const _reportName='gate_d_full_report_v1.json';
  static const _reportLimit=262144;
  Future<File> _reportFile() async {
    final root=await _supportDirectory();
    return File('${root.path}${Platform.pathSeparator}$_reportName');
  }
  static String sanitizedReport(String report)=>report
      .replaceAllMapped(RegExp(r'\b[0-9a-f]{64}\b'),(m)=>m[0]!.substring(0,12)+'[SHA256_REDACTED]')
      .replaceAll(RegExp(r'\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b'),'[SESSION_REDACTED]');
  static void _checkReport(String report){
    if(!report.startsWith('最新真實錄音磁碟 Session ')||
        !report.contains('全程連續性 NOT_VERIFIED')||
        utf8.encode(report).length>_reportLimit||
        report.contains('\u0000'))throw StateError('LAB_D_LOG_REPORT_HOLD');
  }
  // Preserve playback receipts across repeated readback only when the session
  // and every verified committed Part identity match. A changed prefix must
  // not inherit playback evidence from a different byte sequence.
  static final _reportSession=RegExp(r'^最新真實錄音磁碟 Session ([0-9a-f-]{36})；');
  static final _reportPart=RegExp(r'Part [1-3]：[0-9]+–[0-9]+ 樣本；[0-9]+ B；完整 SHA256 [0-9a-f]{64}；原始 PCM 位元組一致');
  static final _previewReceipt=RegExp(r'^預聽紀錄 [0-9T:.\-Z]+（歷史播放，非重新驗證）：Part [1-3](?: 預聽：[0-9]+ ms；(?:已停止|已結束)。實際聽感須由使用者確認。|/[2-3] 接縫預聽：前 [0-9]+ 樣本；後 [0-9]+ 樣本；邊界 [0-9]+；播放 [0-9]+ 樣本。(?:已停止。|已結束。)僅代表本機播放，實際聽感須由使用者確認。)$');
  Future<String> retainDPreviewEvidence(String report) async {
    _checkReport(report);
    // A corrupt previous diagnostic must not prevent a fresh verified readback.
    // Expose the historical failure explicitly; never reuse its playback rows.
    Map<String,String>? saved;
    try {
      saved=await loadDReport();
    } catch (_) {
      record('LAB_D_LOG_PRIOR_REPORT_HOLD');
      return '$report\n先前歷史報告：HOLD_NOT_VERIFIED；未沿用舊預聽證據。';
    }
    if(saved==null)return report;
    final old=saved['report']!;
    final session=_reportSession.firstMatch(report)?.group(1);
    if(session==null||session!=_reportSession.firstMatch(old)?.group(1))return report;
    final parts=_reportPart.allMatches(report).map((m)=>m[0]).toList();
    final prior=_reportPart.allMatches(old).map((m)=>m[0]).toList();
    if(parts.isEmpty||parts.length!=prior.length||
        List.generate(parts.length,(i)=>parts[i]==prior[i]).contains(false))return report;
    final receipts=old.split('\n').where(_previewReceipt.hasMatch).toList();
    final next=receipts.isEmpty?report:[report,...receipts].join('\n');
    _checkReport(next);
    return next;
  }
  /// Validate resource evidence as data, not merely an allowed character set.
  /// A bad resource record must not hide otherwise valid audio evidence.
  static String validatedDResources(Object? value) {
    const hold='RESOURCE_HISTORY_HOLD_NOT_VERIFIED';
    const footer='UNKNOWN_VALUE=-1; RECOVERY_FRAMES_AND_PARTS_NOT_MEASURED';
    if(value is! String||value.length>32768)return hold;
    final lines=value.split('\n');
    if(lines.length<3||lines.length>183||lines.last!=footer)return hold;
    final pattern=RegExp(r'^(START|PERIODIC|PART_OBSERVED|CAPTURE_EXIT_NORMAL|CAPTURE_EXIT_OTHER|RECOVERY_BOOT_CLOCK) ELAPSED_MS=([0-9]{1,12}) FRAMES=([0-9]{1,9}) PARTS=([0-3]) BATTERY_PCT=(-?[0-9]{1,3}) CHARGING=(-1|0|1) FREE_BYTES=(-?[0-9]{1,18}) PSS_KIB=(-?[0-9]{1,12})$');
    var elapsed=-1,frames=-1,parts=-1;
    var terminal=false;
    final history=lines.sublist(1,lines.length-2);
    final status=lines.first;
    if(history.isEmpty){
      if(!{'RESOURCE_HISTORY_ABSENT_NOT_VERIFIED',hold}.contains(status))return hold;
    }else if(!{'RESOURCE_HISTORY_CAPTURE_EXIT_OBSERVED','RESOURCE_HISTORY_LAST_PERSISTED_NOT_TERMINAL'}.contains(status))return hold;
    for(var i=0;i<lines.length-2;i++){
      final recovery=i==history.length;
      final m=pattern.firstMatch(recovery?lines[lines.length-2]:history[i]);
      if(m==null)return hold;
      final kind=m[1]!;
      final n=List.generate(7,(j)=>int.parse(m[j+2]!));
      if(n[1]>144000000||n[3]< -1||n[3]>100||n[5]< -1||n[6]< -1||n[6]==0)return hold;
      if(recovery){
        if(kind!='RECOVERY_BOOT_CLOCK'||n[1]!=0||n[2]!=0)return hold;
      }else{
        if((i==0)!=(kind=='START')||kind=='RECOVERY_BOOT_CLOCK'||terminal||
            n[0]<elapsed||n[1]<frames||n[2]<parts)return hold;
        elapsed=n[0];frames=n[1];parts=n[2];
        terminal=kind.startsWith('CAPTURE_EXIT_');
      }
    }
    if(history.isNotEmpty&&terminal!=(status=='RESOURCE_HISTORY_CAPTURE_EXIT_OBSERVED'))return hold;
    return value;
  }
  Future<void> saveDReport(String report,{String? observedAt}) async {
    _checkReport(report);
    final target=await _reportFile();
    await target.parent.create(recursive:true);
    final temp=await target.parent.createTemp('gate_d_report_write_');
    try{
      final body=jsonEncode({'schema':1,'build':LabBuildInfo.display,
        'source_commit':LabBuildInfo.sourceSha,
        'observed_at':observedAt??DateTime.now().toUtc().toIso8601String(),
        'report':report});
      final payload=jsonEncode({'body':body,'sha256':sha256.convert(utf8.encode(body)).toString()});
      final draft=File('${temp.path}${Platform.pathSeparator}report.json');
      await draft.writeAsString(payload,flush:true);
      await draft.rename(target.path);
      if(await target.readAsString()!=payload)throw StateError('LAB_D_LOG_REPORT_WRITE_HOLD');
    }finally{await temp.delete(recursive:true);}
  }
  Future<Map<String,String>?> loadDReport() async {
    final target=await _reportFile();
    final type=await FileSystemEntity.type(target.path,followLinks:false);
    if(type==FileSystemEntityType.notFound)return null;
    if(type!=FileSystemEntityType.file||await target.length()>_reportLimit*4)
      throw StateError('LAB_D_LOG_REPORT_HOLD');
    final envelope=jsonDecode(await target.readAsString());
    if(envelope is! Map||envelope.length!=2||envelope['body'] is! String||
        envelope['sha256']!=sha256.convert(utf8.encode(envelope['body'] as String)).toString())
      throw StateError('LAB_D_LOG_REPORT_HOLD');
    final data=jsonDecode(envelope['body'] as String);
    if(data is! Map||data.length!=5||data['schema']!=1||data['build']!=LabBuildInfo.display||
        data['source_commit']!=LabBuildInfo.sourceSha||data['report'] is! String||
        data['observed_at'] is! String)throw StateError('LAB_D_LOG_REPORT_HOLD');
    final stamp=DateTime.parse(data['observed_at'] as String);
    if(!stamp.isUtc||stamp.toIso8601String()!=data['observed_at'])
      throw StateError('LAB_D_LOG_REPORT_HOLD');
    _checkReport(data['report'] as String);
    return {'report':data['report'] as String,'observed_at':data['observed_at'] as String};
  }
  Future<String> exportSnapshot({bool fullReport=false}) async {
    final historical=await _historicalReadback();
    final details=<String>[];
    try{
      final saved=await loadDReport();
      if(saved==null){details.add('gate_d_full_report=ABSENT_NOT_VERIFIED');}
      else {
        details.addAll(['gate_d_full_report=HISTORICAL_NOT_REVALIDATED',
          'report_observed_at=${saved['observed_at']}',
          'report_summary_binding=${historical.any((line)=>line.startsWith("${saved['observed_at']} LAB_D_LONG_HISTORICAL_READBACK "))?"SAME_OBSERVATION_TIMESTAMP":"SEPARATE_OR_MISSING_NOT_VERIFIED"}',
          'report_mode=${fullReport?"FULL_USER_REQUESTED":"SANITIZED"}',
          'BEGIN_GATE_D_REPORT',
          fullReport?saved['report']!:sanitizedReport(saved['report']!),
          'END_GATE_D_REPORT']);
      }
    }catch(_){details.add('gate_d_full_report=HOLD_NOT_VERIFIED');}
    return snapshot(historical:[...historical,...details]);
  }
  static const maxEvents = 350;
  static final _code = RegExp(r'^[A-Z][A-Z0-9_]{1,63}$');
  static final _field = RegExp(r'^[a-z][a-z0-9_]{0,31}$');
  static final _safeValue = RegExp(r'^[A-Za-z0-9_+:.@-]{1,80}$');

  void record(String event, [Map<String, Object?> data = const {}]) {
    if (!_code.hasMatch(event)) throw ArgumentError('INVALID_LOG_EVENT');
    final fields = <String>[];
    final sorted = data.keys.toList()..sort();
    for (final key in sorted) {
      if (!_field.hasMatch(key)) continue;
      final value = data[key];
      final displayed = value == null ? 'NULL' : value.toString();
      fields.add('$key=${_safeValue.hasMatch(displayed) ? displayed : 'REDACTED'}');
    }
    _events.add('${DateTime.now().toUtc().toIso8601String()} $event ${fields.join(' ')}'.trimRight());
    if (_events.length > maxEvents) _events.removeAt(0);
  }

  static String failureCode(Object error) {
    final String? raw;
    if (error is StateError) {
      raw = error.message.toString();
    } else if (error is FormatException) {
      raw = error.message;
    } else if (error is PlatformException) {
      raw = error.code;
    } else if (error is FileSystemException) {
      raw = 'LOCAL_FILE_ACCESS_HOLD';
    } else {
      raw = null;
    }
    return raw != null && _code.hasMatch(raw) ? raw : 'UNEXPECTED_OPERATION_HOLD';
  }

  String snapshot({List<String> historical = const []}) => [
    'GROQ_STT_LAB_DIAGNOSTIC_V1',
    'build_version=${LabBuildInfo.versionName}+${LabBuildInfo.versionCode}',
    'source_commit=${LabBuildInfo.sourceSha}',
    'app_id=${LabBuildInfo.applicationId}',
    'offline_only=false',
    'user_confirmed_groq_http_only=true',
    'api_key_not_persisted=true',
    'no_raw_audio_or_transcript=true',
    'event_count=${_events.length}',
    ..._events,
    ...historical,
    '',
  ].join('\n');

  /// User-initiated Android share sheet. No automated transfer or HTTP.
  Future<void> export({bool fullReport=false}) async {
    record('LOG_EXPORT_REQUESTED');
    final root = await _supportDirectory();
    final dir = Directory('${root.path}${Platform.pathSeparator}groq_lab_debug_exports');
    await dir.create(recursive: true);
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final output = File('${dir.path}${Platform.pathSeparator}${LabBuildInfo.exportNameStem}_$stamp.log');
    await output.writeAsString(await exportSnapshot(fullReport:fullReport), encoding: utf8, flush: true);
    await Share.shareXFiles([XFile(output.path, mimeType: 'text/plain')],
        subject: 'Groq Lab v${LabBuildInfo.versionName}+${LabBuildInfo.versionCode} diagnostic log');
  }
}
