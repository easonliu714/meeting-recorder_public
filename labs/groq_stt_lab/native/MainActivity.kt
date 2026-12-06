package com.example.meeting_recorder.public_lab_v55.groq_stt_lab

import android.Manifest
import android.media.MediaPlayer
import android.os.SystemClock
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import android.content.pm.PackageManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** Public isolated Lab v40: no network calls, source deletion or API keys. */
class MainActivity : FlutterActivity() {
    private val audioWorker = Executors.newSingleThreadExecutor()
    private val sealedPreviewRunning = AtomicBoolean(false)
    private val sealedPreviewStop = AtomicBoolean(false)
    private val transcriptPreviewRunning = AtomicBoolean(false)
    private val probeRunning = AtomicBoolean(false)
    private val probeStop = AtomicBoolean(false)
    private var probeForeground = false
    private val multiRunning = AtomicBoolean(false)
    private val multiMode = AtomicInteger(0)
    private val multiCaptured = AtomicInteger(0)
    private val multiCommitted = AtomicInteger(0)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "groq_stt_lab/offline_audio").setMethodCallHandler { call, result ->
            if (call.method == "labBackgroundStatus" || call.method == "labReminderStatus" ||
                call.method == "labDPtsStatus" || call.method=="labDLongStatus") {
                result.success(LabBackgroundRecorderService.status())
                return@setMethodCallHandler
            }
            if (call.method == "labReminderContinue" || call.method == "labReminderEnd") {
                try {
                    if(call.method=="labReminderContinue") LabBackgroundRecorderService.cContinue()
                    else LabBackgroundRecorderService.cEnd()
                    result.success(LabBackgroundRecorderService.status())
                } catch(e:Exception) {
                    val code=e.message?.takeIf { Regex("^LAB_C_[A-Z0-9_]{2,55}_HOLD$").matches(it) }
                        ?: "LAB_C_CHOICE_HOLD"
                    result.error(code,"Simulated reminder choice rejected",null)
                }
                return@setMethodCallHandler
            }
            if (call.method == "labBackgroundStop") {
                LabBackgroundRecorderService.requestStop()
                result.success(null)
                return@setMethodCallHandler
            }
            if(call.method=="labDLongContinue" || call.method=="labDLongEnd") {
                try {
                    if(call.method=="labDLongContinue")LabBackgroundRecorderService.longContinue()
                    else LabBackgroundRecorderService.longEnd()
                    result.success(LabBackgroundRecorderService.status())
                }catch(e:Exception){
                    val code=e.message?.takeIf{Regex("^LAB_D_LONG_[A-Z0-9_]{2,55}_HOLD$").matches(it)}
                        ?:"LAB_D_LONG_CHOICE_HOLD"
                    result.error(code,"Long recording choice held",null)
                }
                return@setMethodCallHandler
            }
            if(call.method=="labDLongStop") {
                if(!LabBackgroundRecorderService.isActive() ||
                   LabBackgroundRecorderService.status()["longMode"]!=true) {
                    result.error("LAB_D_LONG_NOT_ACTIVE_HOLD","Not a long recording",null)
                } else {
                    LabBackgroundRecorderService.requestStop()
                    result.success(null)
                }
                return@setMethodCallHandler
            }
            if (call.method == "labTranscriptPreviewStop") {
                if (transcriptPreviewRunning.get()) sealedPreviewStop.set(true)
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "labTranscriptPreview") {
                val path = call.argument<String>("sourcePath")
                val sha = call.argument<String>("sha256")
                val start = call.argument<Number>("startMs")?.toLong()
                val end = call.argument<Number>("endMs")?.toLong()
                val duration = call.argument<Number>("durationMs")?.toLong()
                if (path.isNullOrBlank() || sha == null ||
                    !Regex("^[a-f0-9]{64}$").matches(sha) ||
                    start == null || end == null || duration == null ||
                    start < 0 || end <= start || end > duration ||
                    duration > 48L * 3600000L || !probeForeground ||
                    LabBackgroundRecorderService.isActive() || probeRunning.get() ||
                    multiRunning.get() || !sealedPreviewRunning.compareAndSet(false, true)) {
                    result.error("LAB_TRANSCRIPT_PLAYBACK_INPUT_HOLD", "Local playback held", null)
                    return@setMethodCallHandler
                }
                sealedPreviewStop.set(false)
                transcriptPreviewRunning.set(true)
                audioWorker.execute {
                    var receipt: Map<String, Any>? = null
                    var failure: String? = null
                    try {
                        receipt = previewTranscript(path, sha, start, end, duration)
                    } catch (e: Exception) {
                        failure = e.message?.takeIf {
                            Regex("^LAB_TRANSCRIPT_[A-Z0-9_]{2,55}_HOLD$").matches(it)
                        } ?: "LAB_TRANSCRIPT_PLAYBACK_HOLD"
                    } finally {
                        transcriptPreviewRunning.set(false)
                        sealedPreviewRunning.set(false)
                    }
                    runOnUiThread {
                        if (failure == null) result.success(receipt)
                        else result.error(failure!!, "Local playback held", null)
                    }
                }
                return@setMethodCallHandler
            }
            if(call.method=="labDLongPreviewStop") {
                sealedPreviewStop.set(true)
                result.success(null)
                return@setMethodCallHandler
            }
            if(call.method=="labDLongBoundaryPreview") {
                val session=call.argument<String>("session")
                val index=call.argument<Int>("index")
                val left=call.argument<String>("leftSha")
                val right=call.argument<String>("rightSha")
                if(session==null||index==null||left==null||right==null||!probeForeground||
                    LabBackgroundRecorderService.isActive()||probeRunning.get()||multiRunning.get()||
                    !sealedPreviewRunning.compareAndSet(false,true)){
                    result.error("LAB_D_LONG_PLAYBACK_BUSY_HOLD","Local playback held",null)
                    return@setMethodCallHandler
                }
                sealedPreviewStop.set(false)
                audioWorker.execute {
                    try {
                        val clip=LabDLongCapture.boundaryClip(applicationContext,session,index,left,right)
                        check(!sealedPreviewStop.get()&&!LabBackgroundRecorderService.isActive()){
                            "LAB_D_LONG_PLAYBACK_CANCELLED_HOLD"
                        }
                        val track=android.media.AudioTrack.Builder()
                            .setAudioAttributes(android.media.AudioAttributes.Builder()
                                .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                                .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH).build())
                            .setAudioFormat(android.media.AudioFormat.Builder()
                                .setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(16000)
                                .setChannelMask(android.media.AudioFormat.CHANNEL_OUT_MONO).build())
                            .setBufferSizeInBytes(clip.pcm.size)
                            .setTransferMode(android.media.AudioTrack.MODE_STATIC).build()
                        try {
                            check(track.write(clip.pcm,0,clip.pcm.size)==clip.pcm.size){
                                "LAB_D_LONG_BOUNDARY_PLAYBACK_HOLD"
                            }
                            check(!sealedPreviewStop.get()&&!LabBackgroundRecorderService.isActive()){
                                "LAB_D_LONG_PLAYBACK_CANCELLED_HOLD"
                            }
                            val total=clip.leftFrames+clip.rightFrames
                            track.play()
                            val start=SystemClock.elapsedRealtime()
                            while(!sealedPreviewStop.get()&&track.playbackHeadPosition<total&&
                                SystemClock.elapsedRealtime()-start<12000L)Thread.sleep(20)
                            val rendered=track.playbackHeadPosition
                            val stopped=sealedPreviewStop.get()
                            check(rendered in 0..total&&(stopped||rendered==total)){
                                "LAB_D_LONG_BOUNDARY_PLAYBACK_HOLD"
                            }
                            runOnUiThread {result.success(mapOf("index" to index,
                                "boundary" to clip.boundary,"leftFrames" to clip.leftFrames,
                                "rightFrames" to clip.rightFrames,"renderedFrames" to rendered,
                                "stopped" to stopped))}
                        }finally{track.release()}
                    }catch(e:Exception){
                        val code=e.message?.takeIf{Regex("^LAB_[A-Z0-9_]{2,55}_HOLD$").matches(it)}
                            ?:"LAB_D_LONG_BOUNDARY_PLAYBACK_HOLD"
                        runOnUiThread{result.error(code,"Local playback held",null)}
                    }finally{sealedPreviewRunning.set(false)}
                }
                return@setMethodCallHandler
            }
            if(call.method=="labDLongPreview") {
                val session=call.argument<String>("session")
                val index=call.argument<Int>("index")
                val sha=call.argument<String>("sha256")
                if(session==null || index==null || sha==null || !probeForeground ||
                   LabBackgroundRecorderService.isActive() || probeRunning.get() ||
                   multiRunning.get() || !sealedPreviewRunning.compareAndSet(false,true)) {
                    result.error("LAB_D_LONG_PLAYBACK_BUSY_HOLD","Local playback held",null)
                    return@setMethodCallHandler
                }
                sealedPreviewStop.set(false)
                audioWorker.execute {
                    try {
                        val wav=LabDLongCapture.previewFile(applicationContext,session,index,sha)
                        check(!sealedPreviewStop.get() && !LabBackgroundRecorderService.isActive()){
                            "LAB_D_LONG_PLAYBACK_CANCELLED_HOLD"
                        }
                        val player=MediaPlayer()
                        try {
                            FileInputStream(wav).use { input -> player.setDataSource(input.fd) }
                            player.prepare()
                            check(!sealedPreviewStop.get() && !LabBackgroundRecorderService.isActive()){
                                "LAB_D_LONG_PLAYBACK_CANCELLED_HOLD"
                            }
                            player.start()
                            val start=SystemClock.elapsedRealtime()
                            while(!sealedPreviewStop.get() && player.isPlaying &&
                                  SystemClock.elapsedRealtime()-start<10000L) Thread.sleep(40)
                            val ms=player.currentPosition
                            val stopped=sealedPreviewStop.get()
                            runOnUiThread {result.success(mapOf("index" to index,
                                "positionMs" to ms,"stopped" to stopped))}
                        }finally{player.release()}
                    }catch(e:Exception){
                        val code=e.message?.takeIf{Regex("^LAB_[A-Z0-9_]{2,55}_HOLD$").matches(it)}
                            ?:"LAB_D_LONG_PLAYBACK_HOLD"
                        runOnUiThread {result.error(code,"Local playback held",null)}
                    }finally{sealedPreviewRunning.set(false)}
                }
                return@setMethodCallHandler
            }
            if(call.method=="labDLongRecover") {
                if(LabBackgroundRecorderService.isActive() || probeRunning.get() ||
                    multiRunning.get()) {
                    result.error("LAB_D_LONG_RECOVERY_BUSY_HOLD","Recording active",null)
                    return@setMethodCallHandler
                }
                audioWorker.execute {
                    try {
                        val proof=LabDLongCapture.recover(applicationContext)
                        runOnUiThread {result.success(proof)}
                    }catch(e:Exception){
                        val code=e.message?.takeIf{Regex("^LAB_[A-Z0-9_]{2,55}_HOLD$").matches(it)}
                            ?:"LAB_D_LONG_RECOVERY_HOLD"
                        runOnUiThread {result.error(code,"Long readback held",null)}
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "labDPtsStop") {
                if(LabBackgroundRecorderService.status()["dMode"]!=true) {
                    result.error("LAB_D_NOT_ACTIVE_HOLD","Not a D pilot",null)
                } else {
                    LabBackgroundRecorderService.requestStop()
                    result.success(null)
                }
                return@setMethodCallHandler
            }
            if (call.method == "labDPtsRecover") {
                if(LabBackgroundRecorderService.isActive() || probeRunning.get() ||
                    multiRunning.get()) {
                    result.error("LAB_D_RECOVERY_BUSY_HOLD","Stop recording before readback",null)
                    return@setMethodCallHandler
                }
                audioWorker.execute {
                    try {
                        val proof=LabMultiPartCapture.recoverD(applicationContext)
                        runOnUiThread {result.success(proof)}
                    } catch(e:Exception) {
                        val code=e.message?.takeIf {Regex("^LAB_[A-Z0-9_]{2,55}_HOLD$").matches(it)}
                            ?: "LAB_D_RECOVERY_HOLD"
                        runOnUiThread {result.error(code,"D read-only recovery held",null)}
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "labBackgroundStart" || call.method == "labReminderStart" ||
                call.method == "labDPtsStart" || call.method=="labDLongStart") {
                if (!probeForeground || sealedPreviewRunning.get() || probeRunning.get() || multiRunning.get() ||
                    LabBackgroundRecorderService.isActive()) {
                    result.error("LAB_B_BUSY_OR_BACKGROUND_HOLD","Explicit visible start required",null)
                    return@setMethodCallHandler
                }
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO),40130)
                    result.error("LAB_MIC_PERMISSION_REQUIRED_HOLD","Explicit permission required",null)
                    return@setMethodCallHandler
                }
                if (android.os.Build.VERSION.SDK_INT>=33 &&
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS),40131)
                    result.error("LAB_B_NOTIFICATION_PERMISSION_HOLD","Visible notification required",null)
                    return@setMethodCallHandler
                }
                try {
                    LabBackgroundRecorderService.begin(applicationContext,
                        acceleratedC=call.method=="labReminderStart",
                         hardwareD=call.method=="labDPtsStart",
                         longD=call.method=="labDLongStart")
                    result.success(LabBackgroundRecorderService.status())
                } catch (e:Exception) {
                    val code=e.message?.takeIf{Regex("^[A-Z][A-Z0-9_]{1,63}$").matches(it)}
                        ?:"LAB_B_SERVICE_START_HOLD"
                    result.error(code,"Background service held",null)
                }
                return@setMethodCallHandler
            }
            if (call.method == "labMultiProgress") {
                result.success(mapOf("frames" to multiCaptured.get(), "committed" to multiCommitted.get()))
                return@setMethodCallHandler
            }
            if (call.method == "labMultiInterrupt" || call.method == "labMultiFinish") {
                if (multiRunning.get()) multiMode.compareAndSet(0, if (call.method == "labMultiInterrupt") 1 else 2)
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "labMultiStart" || call.method == "labMultiRecover") {
                val capture = call.method == "labMultiStart"
                if (!probeForeground || sealedPreviewRunning.get() || probeRunning.get() || multiRunning.get() || LabBackgroundRecorderService.isActive()) {
                    result.error("LAB_MULTI_BUSY_OR_BACKGROUND_HOLD","Explicit foreground action required",null)
                    return@setMethodCallHandler
                }
                if (capture && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO),40130)
                    result.error("LAB_MIC_PERMISSION_REQUIRED_HOLD","Explicit user permission required",null)
                    return@setMethodCallHandler
                }
                multiRunning.set(true)
                multiMode.set(0);multiCaptured.set(0);multiCommitted.set(0)
                audioWorker.execute {
                    try {
                        val out=if(capture) LabMultiPartCapture.capture(applicationContext,multiMode,multiCaptured,multiCommitted)
                            else LabMultiPartCapture.recover(applicationContext)
                        runOnUiThread { result.success(out) }
                    } catch (error:Exception) {
                        val code=error.message?.takeIf { Regex("^[A-Z][A-Z0-9_]{1,63}$").matches(it) }
                            ?: "LAB_MULTI_CAPTURE_OR_STORAGE_HOLD"
                        runOnUiThread { result.error(code,"Local multi-Part operation held",null) }
                    } finally { multiRunning.set(false) }
                }
                return@setMethodCallHandler
            }
            if (call.method == "stopLabMicInterruptProbe") {
                probeStop.set(true)
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "startLabMicInterruptProbe") {
                if(sealedPreviewRunning.get()) {result.error("LAB_D_LONG_PLAYBACK_BUSY_HOLD","Local playback active",null);return@setMethodCallHandler}
                if (!probeForeground) {
                    result.error("LAB_MIC_INTERRUPT_FOREGROUND_HOLD", "Foreground required", null)
                    return@setMethodCallHandler
                }
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                    != PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 40130)
                    result.error("LAB_MIC_PERMISSION_REQUIRED_HOLD",
                        "Explicit user permission required", null)
                    return@setMethodCallHandler
                }
                if (!probeRunning.compareAndSet(false, true)) {
                    result.error("LAB_MIC_INTERRUPT_BUSY_HOLD", "Probe already running", null)
                    return@setMethodCallHandler
                }
                probeStop.set(false)
                audioWorker.execute {
                    try {
                        val proof = LabMicPartRecorder.captureInterruptProbe(applicationContext) {
                            probeStop.get()
                        }
                        runOnUiThread { result.success(proof) }
                    } catch (error: Exception) {
                        val code = error.message
                            ?.takeIf { Regex("^[A-Z][A-Z0-9_]{1,63}$").matches(it) }
                            ?: "LAB_MIC_INTERRUPT_CAPTURE_HOLD"
                        runOnUiThread { result.error(code, "Local probe held", null) }
                    } finally {
                        probeRunning.set(false)
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method == "captureLabMicParts") {
                if(sealedPreviewRunning.get()) {result.error("LAB_D_LONG_PLAYBACK_BUSY_HOLD","Local playback active",null);return@setMethodCallHandler}
                // Never start microphone capture automatically after permission.
                // An explicit second user tap is required on permission grant.
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                    != PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 40130)
                    result.error("LAB_MIC_PERMISSION_REQUIRED_HOLD",
                        "Explicit user permission required", null)
                    return@setMethodCallHandler
                }
                audioWorker.execute {
                    try {
                        val proof = LabMicPartRecorder.capture(applicationContext)
                        runOnUiThread { result.success(proof) }
                    } catch (error: Exception) {
                        val code = error.message
                            ?.takeIf { Regex("^[A-Z][A-Z0-9_]{1,63}$").matches(it) }
                            ?: "LAB_MIC_CAPTURE_FAILURE_HOLD"
                        runOnUiThread {
                            result.error(code, "Local microphone capture held", null)
                        }
                    }
                }
                return@setMethodCallHandler
            }
            if (call.method != "inspectAudio" && call.method != "decodeAudioWindow" &&
                call.method != "inspectPartPts") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val sourcePath = call.argument<String>("sourcePath")
            if (sourcePath.isNullOrBlank()) {
                result.error("LAB_AUDIO_MISSING_SOURCE", "Missing source path", null)
                return@setMethodCallHandler
            }
            val startMs = call.argument<Number>("startMs")?.toLong()
            val endMs = call.argument<Number>("endMs")?.toLong()
            if (call.method == "decodeAudioWindow" &&
                (startMs == null || endMs == null)) {
                result.error("LAB_AUDIO_BAD_WINDOW", "Missing time window", null)
                return@setMethodCallHandler
            }
            audioWorker.execute {
                try {
                    val output = when (call.method) {
                        "inspectAudio" -> GroqLabAudioDecoder.inspectSource(sourcePath)
                        "inspectPartPts" -> GroqLabAudioDecoder.inspectSourcePts(sourcePath)
                        else -> GroqLabAudioDecoder.decodeWindow(
                            applicationContext, sourcePath,
                            requireNotNull(startMs), requireNotNull(endMs))
                    }
                    runOnUiThread { result.success(output) }
                } catch (error: Exception) {
                    // Only forward symbolic diagnostic codes. Never send native
                    // paths, filenames, decoded bytes, or raw exception text.
                    val code = error.message
                        ?.takeIf { Regex("^[A-Z][A-Z0-9_]{1,63}$").matches(it) }
                        ?: "LAB_AUDIO_DECODE_HOLD"
                    runOnUiThread {
                        result.error(code,
                            "Offline audio operation failed closed",
                            (error as? LabPcmWindowEvidence)?.safeMetrics
                                ?: (error as? LabLeadingPtsEvidence)?.safeMetrics)
                    }
                }
            }
        }
    }

    // The player consumes the same private descriptor that was independently
    // hashed, not a reopened external path. The selected original is read-only.
    private fun previewTranscript(path: String, sha: String, start: Long,
                                  end: Long, duration: Long): Map<String, Any> {
        fun active() {
            check(!sealedPreviewStop.get() && !LabBackgroundRecorderService.isActive()) {
                "LAB_TRANSCRIPT_CANCELLED_HOLD"
            }
        }
        val original = File(path)
        val cap = 512L * 1024L * 1024L
        check(original.isFile && original.length() in 1..cap) {
            "LAB_TRANSCRIPT_FILE_HOLD"
        }
        val snapshot = File.createTempFile("lab_transcript_", ".media", cacheDir)
        try {
            var count = 0L
            val buffer = ByteArray(65536)
            FileInputStream(original).use { input ->
                FileOutputStream(snapshot).use { out ->
                    while (true) {
                        active()
                        val n = input.read(buffer)
                        if (n == -1) break
                        count += n
                        check(count <= cap) { "LAB_TRANSCRIPT_FILE_HOLD" }
                        out.write(buffer, 0, n)
                    }
                    out.fd.sync()
                }
            }
            check(count > 0 && snapshot.length() == count) { "LAB_TRANSCRIPT_FILE_HOLD" }
            FileInputStream(snapshot).use { verified ->
                val digest = MessageDigest.getInstance("SHA-256")
                while (true) {
                    active()
                    val n = verified.read(buffer)
                    if (n == -1) break
                    digest.update(buffer, 0, n)
                }
                val actual = digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
                check(actual == sha) { "LAB_TRANSCRIPT_SHA_HOLD" }
                verified.channel.position(0)
                active()
                val player = MediaPlayer()
                try {
                    player.setDataSource(verified.fd, 0, count)
                    player.prepare()
                    val mediaDuration = player.duration.toLong()
                    check(mediaDuration > 0 && end <= mediaDuration &&
                          kotlin.math.abs(mediaDuration - duration) <= 1000) {
                        "LAB_TRANSCRIPT_DURATION_HOLD"
                    }
                    active()
                    val seek = CountDownLatch(1)
                    player.setOnSeekCompleteListener { seek.countDown() }
                    if (android.os.Build.VERSION.SDK_INT >= 26)
                        player.seekTo(start, MediaPlayer.SEEK_CLOSEST)
                    else player.seekTo(start.toInt())
                    val deadline = SystemClock.elapsedRealtime() + 5000
                    while (!seek.await(40, TimeUnit.MILLISECONDS)) {
                        active()
                        check(SystemClock.elapsedRealtime() < deadline) {
                            "LAB_TRANSCRIPT_SEEK_TIMEOUT_HOLD"
                        }
                    }
                    val reached = player.currentPosition.toLong()
                    check(kotlin.math.abs(reached - start) <= 250 && reached < end) {
                        "LAB_TRANSCRIPT_SEEK_POSITION_HOLD"
                    }
                    active()
                    player.start()
                    val stopAt = minOf(end, start + 10000)
                    val startedAt = SystemClock.elapsedRealtime()
                    while (!sealedPreviewStop.get() && player.isPlaying &&
                           player.currentPosition.toLong() < stopAt &&
                           SystemClock.elapsedRealtime() - startedAt < 10000) {
                        Thread.sleep(25)
                    }
                    return mapOf("requestedMs" to start, "seekMs" to reached,
                        "positionMs" to player.currentPosition.toLong(),
                        "stopped" to sealedPreviewStop.get())
                } finally {
                    player.release()
                }
            }
        } finally {
            // Only the uniquely owned cache copy is removed, never the source.
            snapshot.delete()
        }
    }

    override fun onResume() {
        super.onResume()
        probeForeground = true
        LabBackgroundRecorderService.setUiForeground(true)
    }

    override fun onPause() {
        sealedPreviewStop.set(true)
        probeForeground = false
        LabBackgroundRecorderService.setUiForeground(false)
        if (probeRunning.get()) probeStop.set(true)
        if (multiRunning.get()) multiMode.compareAndSet(0,1)
        super.onPause()
    }

    override fun onDestroy() {
        sealedPreviewStop.set(true)
        probeStop.set(true)
        multiMode.compareAndSet(0,1)
        audioWorker.shutdownNow()
        super.onDestroy()
    }
}
