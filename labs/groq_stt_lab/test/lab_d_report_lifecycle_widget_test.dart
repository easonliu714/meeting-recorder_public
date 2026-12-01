import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:groq_stt_lab/lab_d_long_panel.dart';
import 'package:groq_stt_lab/lab_debug_log.dart';

void main() {
  testWidgets('durable report survives resume, status failure and panel restart', (tester) async {
    const channel=MethodChannel('groq_stt_lab/offline_audio');
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var fail=false;
    var calls=0;
    messenger.setMockMethodCallHandler(channel,(call) async {
      expect(call.method,'labDLongStatus');
      calls++;
      if(fail)throw PlatformException(code:'LAB_D_LONG_STATUS_HOLD');
      return {'longMode':true,'phase':'completed','longPhase':'NONE',
        'longElapsedMs':90000,'frames':1440000,'committed':1,
        'longHourSeen':false,'longPending':false,'longHourFrames':0};
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(channel,null));
    const report='最新真實錄音磁碟 Session 12345678-1234-1234-1234-123456789abc；'
      '全程連續性 NOT_VERIFIED。完整報告測試；Part 1 PCM 1440000。';
    const stamp='2026-12-01T00:00:00.000Z';
    final dir=(await tester.runAsync(()=>Directory.systemTemp.createTemp('lab_d_widget_')))!;
    addTearDown(()=>dir.delete(recursive:true));
    final journal=LabDebugJournal(supportDirectory:() async=>dir);
    await tester.runAsync(()=>journal.saveDReport(report,observedAt:stamp));
    final key=find.byKey(const Key('gate-d-durable-report'));
    Widget panel()=>MaterialApp(home:Scaffold(body:SingleChildScrollView(child:LabDLongPanel(debug:journal))));
    Future<void> restore() async {
      await tester.runAsync(() async {
        await tester.pumpWidget(panel());
        for(var i=0;i<100&&key.evaluate().isEmpty;i++){
          await Future<void>.delayed(const Duration(milliseconds:10));
          await tester.pump();
        }
      });
      expect(key,findsOneWidget);
      expect(tester.widget<SelectableText>(key).data,report);
    }
    await restore();
    expect(find.text('歷史核對報告（未重新驗證）'),findsOneWidget);
    final before=calls;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(calls,greaterThan(before));
    expect(tester.widget<SelectableText>(key).data,report);
    fail=true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('HOLD：'),findsOneWidget);
    expect(tester.widget<SelectableText>(key).data,report);
    await tester.pumpWidget(const SizedBox.shrink());
    fail=false;
    await restore();
    final exported=(await tester.runAsync(()=>journal.exportSnapshot(fullReport:true)))!;
    expect(exported,contains(report));
    expect(exported,contains('report_observed_at=$stamp'));
    expect(exported,isNot(contains('LAB_D_LONG_READBACK_OK')));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
