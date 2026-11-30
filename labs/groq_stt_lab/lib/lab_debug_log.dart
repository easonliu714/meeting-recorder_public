import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

/// Stable build identity shown to Owner and embedded in every exported log.
final class LabBuildInfo {
  const LabBuildInfo._();
  static const versionName = '0.4.44';
  static const versionCode = 49;
  static const applicationId = 'com.example.meeting_recorder.public_lab_v49.groq_stt_lab';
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
  // Only the validated Gate D readback summary is durable. Never persist the
  // generic journal, session IDs, recording hashes, file paths or provider data.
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
  Future<void> recordDReadback(Map<String,Object?> data) async {
    final checked=_validatedReadback(data);
    final target=await _readbackFile();
    final root=target.parent;
    await root.create(recursive:true);
    final temp=await root.createTemp('gate_d_readback_write_');
    try{
      final draft=File('${temp.path}${Platform.pathSeparator}evidence.json');
      final payload=jsonEncode({
        'schema':1,'build':LabBuildInfo.display,
        'source_commit':LabBuildInfo.sourceSha,
        'observed_at':DateTime.now().toUtc().toIso8601String(),
        'data':checked,
      });
      await draft.writeAsString(payload,encoding:utf8,flush:true);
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
      final raw=jsonDecode(await file.readAsString(encoding:utf8));
      if(raw is! Map<String,dynamic>||raw.length!=5||raw['schema']!=1||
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
  Future<String> exportSnapshot() async {
    final historical=await _historicalReadback();
    return snapshot(historical:historical);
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
  Future<void> export() async {
    record('LOG_EXPORT_REQUESTED');
    final root = await _supportDirectory();
    final dir = Directory('${root.path}${Platform.pathSeparator}groq_lab_debug_exports');
    await dir.create(recursive: true);
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final output = File('${dir.path}${Platform.pathSeparator}${LabBuildInfo.exportNameStem}_$stamp.log');
    await output.writeAsString(await exportSnapshot(), encoding: utf8, flush: true);
    await Share.shareXFiles([XFile(output.path, mimeType: 'text/plain')],
        subject: 'Groq Lab v${LabBuildInfo.versionName}+${LabBuildInfo.versionCode} diagnostic log');
  }
}
