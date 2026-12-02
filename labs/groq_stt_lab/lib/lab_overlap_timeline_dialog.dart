import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'lab_overlap_timeline_report.dart';

/// Export only on explicit user action. The report is not Debug Log data.
Future<bool> showLabOverlapTimelineDialog(
    BuildContext context, LabOverlapTimelineReport report) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('離線時間軸與重疊複核'),
        scrollable: true,
        content: SizedBox(width: 520, child: SelectableText(report.text,
          key: const Key('overlap-timeline-report'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false),
            child: const Text('關閉')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true),
            child: const Text('匯出時間軸複核稿')),
        ],
      ),
    ) == true;

Future<void> shareLabOverlapTimelineReport(
    LabOverlapTimelineReport report) async {
  final root = await getApplicationSupportDirectory();
  final dir = Directory(root.path + Platform.pathSeparator +
      'groq_lab_user_exports');
  await dir.create(recursive: true);
  final file = File(dir.path + Platform.pathSeparator + 'overlap_review_' +
      DateTime.now().toUtc().microsecondsSinceEpoch.toString() + '.txt');
  await file.writeAsString(report.text, flush: true);
  await Share.shareXFiles([XFile(file.path, mimeType: 'text/plain')],
      subject: '離線時間軸與重疊複核稿（非最終逐字稿）');
}
