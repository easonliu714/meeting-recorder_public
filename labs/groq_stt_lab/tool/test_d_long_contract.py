"""Gate D real 60/120 minute bounded physical recording contracts, with negative safety gates."""
import unittest
from pathlib import Path
LAB=Path(__file__).resolve().parents[1]
CAPTURE=(LAB/"native/LabDLongCapture.kt").read_text(encoding="utf8")
CLOCK=(LAB/"native/LabDLongClock.kt").read_text(encoding="utf8")
PTS=(LAB/"native/LabDLongPts.kt").read_text(encoding="utf8")
SERVICE=(LAB/"native/LabBackgroundRecorderService.kt").read_text(encoding="utf8")
ACTIVITY=(LAB/"native/MainActivity.kt").read_text(encoding="utf8")
UI=(LAB/"lib/lab_d_long_panel.dart").read_text(encoding="utf8")
BOOT=(LAB/"tool/bootstrap.sh").read_text(encoding="utf8")
WORKFLOW=(LAB.parent.parent/".github/workflows/public-groq-lab-v021-debug-apk.yml").read_text(encoding="utf8")
class DLongContracts(unittest.TestCase):
    def test_true_60_120_150_not_simulated(self):
        for token in ("HOUR_MS=60L*60L*1000L","REMINDER_MS=120L*60L*1000L",
                      "CAP_MS=150L*60L*1000L","HOUR_CHECKPOINT",
                      "FOREGROUND_REMINDER","BACKGROUND_NOTIFICATION",
                      "continueRecording()","endRecording()",
                      "LAB_D_LONG_CLOCK_REGRESSION_HOLD"):
            self.assertIn(token,CLOCK)
        self.assertNotIn("C_SPEED",CLOCK)
        self.assertIn("val event=longModel.tick(SystemClock.elapsedRealtime()",SERVICE)
        self.assertIn("真實錄音：已達 120 分鐘",SERVICE)
        self.assertIn('LONG_CHANNEL="lab_d_long_reminder_v40"',SERVICE)
        self.assertIn("IMPORTANCE_HIGH",SERVICE)
        self.assertIn("START_NOT_STICKY",SERVICE)
    def test_actual_pcm_and_gap_unknown_not_sample_clock(self):
        for token in ("PART_BYTES=115200000","PART_LIMIT=3","MAX_BYTES=288000000",
                      "MIN_FREE=1250000000L","REMAINING_SAFE",
                      "ArrayBlockingQueue<ByteArray>(2048)",
                      "recorder.getTimestamp(timestamp,AudioTimestamp.TIMEBASE_MONOTONIC)",
                      "timestamp.framePosition","timestamp.nanoTime",
                      "SystemClock.elapsedRealtimeNanos()",
                      "LabMultiPartSink(dir,id,PART_BYTES,PART_LIMIT",
                      "latest_long_attempt_v1.txt",
                      "LabDLongPts.publish","LabDLongPts.read",
                      "sourceIdentity\" to \"NOT_VERIFIED",
                      "StandardCopyOption.ATOMIC_MOVE"):
            self.assertIn(token,CAPTURE)
        self.assertNotIn("C_SPEED",CAPTURE)
        self.assertNotIn("File.delete",CAPTURE)
        self.assertNotIn("silence",CAPTURE)
        for token in ("HARDWARE_PTS_OBSERVED_NOT_GAP_FREE",
                      "LAB_D_LONG_PTS_RESET_OR_STALL_HOLD",
                      "LAB_D_LONG_PTS_UNALIGNED_HOLD",
                      "StandardOpenOption.CREATE_NEW","ch.force(true)",
                      "NOT_VERIFIED"):
            self.assertIn(token,PTS)
    def test_signed_crosswalk_and_current_app_open_version(self):
        for token in ("fun crosswalk", "hardwareMinusPcm",
                      "hardwareClockMinusFramesNs", "POSSIBLE_GAP",
                      "POSSIBLE_OVERLAP", "RESET_OR_STALL",
                      "WITHIN_DIAGNOSTIC_BOUND_NOT_GAP_FREE",
                      "crosses60", "crosses120", "observedElapsedNs"):
            self.assertIn(token, PTS)
        self.assertIn("LabDLongPts.crosswalk(pts)", CAPTURE)
        self.assertIn("ptsIntervals", UI)
        self.assertIn("LAB_D_LONG_PTS_CROSSWALK_HOLD", UI)
        main=(LAB/"lib/main.dart").read_text(encoding="utf8")
        self.assertIn("${LabBuildInfo.versionName}+${LabBuildInfo.versionCode}", main)
        self.assertNotIn("'version': '0.4.34+39'", main)
    def test_versioned_monotonic_observation_not_cross_clock_gap_free(self):
        for token in ("val beforeElapsed=SystemClock.elapsedRealtimeNanos()",
                      "val beforeMono=System.nanoTime()", "val afterMono=System.nanoTime()",
                      "val afterElapsed=SystemClock.elapsedRealtimeNanos()",
                      "LabDLongPts.Observation(id.toString(),recorderLifetime",
                      "ptsObservations", "ptsProvenance", "if(index==1)5000000000L"):
            self.assertIn(token,CAPTURE)
        for token in ("LEGACY_TIMEBASE_NOT_VERIFIED","FUTURE_TIMESTAMP_HOLD","WIDE_WINDOW_HOLD",
                      "POSSIBLE_SUSPEND_HOLD","CLOCK_DISCONTINUITY_HOLD",
                      "LOCAL_SESSION_RECORDER_BOUND_NOT_ATTESTED","LAB_D_LONG_PTS_PROVENANCE_HOLD",
                      'tokens[0]=="v2"','tokens[0]=="v1"'):
            self.assertIn(token,PTS)
        self.assertNotIn("s.hardwareNs!!<=s.observedMonoNs",PTS)
        self.assertIn("PTS 同時基取樣證據",UI)
        self.assertIn("跨程序來源身分：NOT_VERIFIED",UI)
    def test_committed_pts_coverage_never_extrapolates(self):
        for token in ("fun coverage", "PAIR_OUTSIDE_COMMITTED_NOT_VERIFIED",
                      "UNOBSERVED_NOT_VERIFIED", "BOUNDARY_SAMPLE_ONLY_NOT_VERIFIED",
                      "partEnds.dropLast(1)", "LAB_D_LONG_PTS_EXTENT_HOLD",
                      '"continuity" to "NOT_VERIFIED"'):
            self.assertIn(token,PTS)
        self.assertIn("LabDLongPts.coverage(pts,parts.map{it.end}",CAPTURE)
        self.assertIn("已提交 PCM 證據覆蓋",UI)
        self.assertIn("實體已提交 Part 邊界",UI)
        self.assertIn("pts_unknown_frames",UI)
    def test_actual_boundary_and_normal_stop_query_schedule(self):
        for token in ("fun shouldSample", "BOUNDARY_LEAD_FRAMES=16000L",
                      "capturedFrames in physicalBoundaries", "count>=MAX_COUNT-1",
                      "capturedFrames<=lastSampleFrames"):
            self.assertIn(token, PTS)
        for token in ("fun recordPts()", "LabDLongPts.shouldSample",
                      "lastPtsFrame=total.toLong()/2", "terminal=true",
                      "normal.set(normalStop)"):
            self.assertIn(token, CAPTURE)
        self.assertLess(CAPTURE.index("terminal=true"),CAPTURE.index("recorder.stop()"))
        self.assertIn("封存末端 PTS",UI)
        self.assertIn("pts_endpoint_state",UI)
    def test_local_manifest_is_bound_and_read_only_on_recovery(self):
        for token in ("fun beginManifest", "fun manifestState", "capture_session_v1.txt",
                      "capture_manifest_v1.txt", "LOCAL_MANIFEST_MATCH_NOT_ATTESTED",
                      "LOCAL_MANIFEST_MISSING_NOT_VERIFIED", "LOCAL_MANIFEST_UNSEALED_NOT_VERIFIED",
                      "LAB_D_LONG_MANIFEST_MISMATCH_HOLD", "LAB_D_LONG_MANIFEST_BINDING_HOLD"):
            self.assertIn(token,PTS)
        self.assertLess(CAPTURE.index("LabDLongPts.beginManifest"),CAPTURE.index("recorder.startRecording()"))
        self.assertIn("LabDLongPts.manifestState(dir,pts",CAPTURE)
        self.assertIn("verifyOriginal=true,sealManifest=normal.get()",CAPTURE)
        self.assertIn("本機封存證據清冊",UI)
        self.assertIn("'manifest_state':manifest",UI)
    def test_committed_prefix_checkpoint_not_rebuilt_on_recovery(self):
        proof=(LAB/"native/LabMultiPartProof.kt").read_text()
        for token in ("fun publishPrefix", "fun prefixState", "capture_prefix_",
                      "LOCAL_PREFIX_MISSING_NOT_VERIFIED", "LAB_D_LONG_PREFIX_ORPHAN_HOLD",
                      "LAB_D_LONG_PREFIX_MISMATCH_HOLD"):
            self.assertIn(token,PTS)
        self.assertIn("onVerifiedPart={r->LabDLongPts.publishPrefix",CAPTURE)
        self.assertIn("LabDLongPts.prefixState(dir,records)",CAPTURE)
        self.assertLess(proof.index("proof.verifyRaw(receipt)"),proof.index("callback(receipt)"))
        self.assertIn("已提交 Part 持久化檢查點",UI)
        self.assertIn("'prefix_state':prefixState",UI)
    def test_uncommitted_tail_readback_never_promotes_or_exports_digest(self):
        proof=(LAB/"native/LabMultiPartProof.kt").read_text(encoding="utf8")
        for token in ("fun inspectTail", "LOCAL_TAIL_RAW_WAV_OBSERVED_NOT_COMMITTED",
                      "LOCAL_TAIL_NONE_OBSERVED_NOT_VERIFIED", "LAB_D_LONG_TAIL_HOLD"):
            self.assertIn(token,proof)
        self.assertIn("inspectTail(parts.size,PART_LIMIT,proof?.finished==true)",CAPTURE)
        self.assertIn("未提交尾段唯讀證據",UI)
        for token in ('Future<void> _recover()', 'recordDReadback(summary,observedAt:stamp)', 'final tailLine='):
            self.assertEqual(UI.count(token),1)
        self.assertIn("'tail_state':tailState",UI)
        self.assertIn("'tail_wav_bytes':tailWav",UI)
        payload=UI.split("final summary=<String,Object?>{",1)[1].split("};",1)[0]
        self.assertNotIn("rawSha",payload)
        self.assertNotIn("wavSha",payload)
    def test_sealed_wav_preview_is_local_and_requires_verified_receipt(self):
        proof=(LAB/"native/LabMultiPartProof.kt").read_text()
        for token in ("fun verifyRaw", "fun verifiedWav", "recoverSnapshot().receipts",
                      "LAB_D_LONG_UNCOMMITTED_PLAYBACK_HOLD",
                      "LAB_D_LONG_PLAYBACK_SHA_HOLD", "LAB_D_LONG_RAW_MATCH_HOLD"):
            self.assertIn(token,proof)
        for token in ("previewFile", "verifiedWav(index,sha)", '"sha256" to p.sha',
                      '"rawMatches" to verifyOriginal'):
            self.assertIn(token,CAPTURE)
        for token in ('"labDLongPreview"', '"labDLongPreviewStop"', "FileInputStream(wav)",
                      "player.release()", "sealedPreviewStop.set(true)", "10000L"):
            self.assertIn(token,ACTIVITY)
        for token in ("唯讀預聽 Part", "停止預聽", "完整 SHA256", "rawMatches",
                      "LAB_D_LONG_PREVIEW_RESULT"):
            self.assertIn(token,UI)
        self.assertNotIn("sourcePath",UI)
    def test_boundary_preview_reads_only_committed_adjacent_pcm(self):
        proof=(LAB/"native/LabMultiPartProof.kt").read_text()
        for token in ("fun boundaryClip", "left.end==right.start", "verifyRaw(left);verifyRaw(right)",
                      "minOf(80000L", 'RandomAccessFile(wav,"r")', "input.readFully"):
            self.assertIn(token,proof)
        self.assertIn("LabDLongCapture.boundaryClip",ACTIVITY)
        self.assertIn("AudioTrack.MODE_STATIC",ACTIVITY)
        self.assertIn("track.release()",ACTIVITY)
        self.assertIn("唯讀接縫預聽 Part",UI)
        self.assertIn("LAB_D_LONG_BOUNDARY_PREVIEW_RESULT",UI)
    def test_full_report_and_resource_capture_are_separate_from_live_status(self):
        journal=(LAB/"lib/lab_debug_log.dart").read_text()
        self.assertIn("saveDReport(report,observedAt:stamp)",UI)
        self.assertIn("SelectableText(_readback",UI)
        self.assertNotIn("_readback=",UI.split("Future<void> _refresh()",1)[1].split("Future<void> _prompt()",1)[0])
        self.assertIn("gate_d_full_report=HISTORICAL_NOT_REVALIDATED",journal)
        self.assertIn("sanitizedReport",journal)
        self.assertIn("ResourceProbe(context,dir,frames,committed)",CAPTURE)
        self.assertIn("RESOURCE_HISTORY_LAST_PERSISTED_NOT_TERMINAL",PTS)
        self.assertIn("LabDResourceLedger.append(dir,rows,row)",CAPTURE)
        self.assertIn("LabDResourceLedger.history(dir)",CAPTURE)
        for token in ('"hardwareFrame" to s.hardwareFrames','"hardwareNs" to s.hardwareNs',
                      '"beforeMonoNs"','"afterElapsedNs"'):
            self.assertIn(token,PTS)
        for token in ("rawReceipts", "硬體 framePosition", "硬體 timestamp ns", "MONOTONIC ns"):
            self.assertIn(token,UI)
        self.assertIn("android.os.Debug.getPss()",CAPTURE)
        self.assertIn("resources.finish(",CAPTURE)
    def test_user_tap_permissions_and_verdict_truth(self):
        for token in ('"labDLongStart"','"labDLongStop"','"labDLongStatus"',
                      '"labDLongRecover"','"labDLongContinue"','"labDLongEnd"',
                      "probeForeground","RECORD_AUDIO",
                      "POST_NOTIFICATIONS", "LabDLongCapture.recover("):
            self.assertIn(token,ACTIVITY)
        for token in ("開始真實最長 150 分鐘錄音",
                      "查詢真實錄音與 60 分鐘檢查點",
                      "繼續錄音","結束並封存",
                      "核對真實錄音 Part／硬體 PTS／SHA",
                      "不補零","NOT_VERIFIED",
                      "1.25 GB","RegExp", "不等於"):
            if token=="不等於":
                self.assertIn("不證明聲學",UI)
            else:self.assertIn(token,UI)
        self.assertIn('LabDLongCapture.kt',BOOT)
        self.assertIn("LabDLongClockHostTest.kt",WORKFLOW)
        self.assertIn("LabDLongPtsHostTest.kt",WORKFLOW)
        self.assertIn("GATE_D_REAL_60_120_MINUTE_SOURCE=IMPLEMENTED_NOT_OWNER_TESTED",WORKFLOW)
if __name__=="__main__":unittest.main()
