package com.example.meeting_recorder.public_lab_v55.groq_stt_lab
object LabDLongClockHostTest {
  @JvmStatic fun main(args:Array<String>) {
    val hour=LabDLongClock.HOUR_MS;val reminder=LabDLongClock.REMINDER_MS
    fun rejects(f:()->Unit) {check(runCatching{f()}.isFailure)}
    val m=LabDLongClock(500L)
    check(m.tick(500L+hour-1,true,true)==LabDLongClock.Delivery.NONE)
    check(m.tick(500L+hour,true,true)==LabDLongClock.Delivery.HOUR_CHECKPOINT)
    check(m.checkpoint())
    check(m.tick(500L+reminder-1,false,true)==LabDLongClock.Delivery.NONE)
    check(m.tick(500L+reminder,false,true)==LabDLongClock.Delivery.BACKGROUND_NOTIFICATION)
    check(m.pending())
    check(m.tick(500L+reminder+10000,false,true)==LabDLongClock.Delivery.NONE)
    rejects {m.tick(500L,false,true)}
    m.continueRecording()
    check(!m.pending() && m.phase()==LabDLongClock.Phase.CONTINUED)
    check(m.tick(500L+reminder+1800000,true,true)==LabDLongClock.Delivery.NONE)
    rejects{m.continueRecording()}
    m.endRecording();m.sealed(true)
    check(m.phase()==LabDLongClock.Phase.SEALED)
    val early=LabDLongClock(0)
    early.tick(reminder+1,true,false)
    check(!early.checkpoint() && !early.pending())
    early.stopWithoutChoice()
    rejects{early.endRecording()}
    val foreground=LabDLongClock(0)
    foreground.tick(hour,true,true)
    check(foreground.tick(reminder,true,true)==LabDLongClock.Delivery.FOREGROUND_REMINDER)
    foreground.endRecording(); rejects{foreground.sealed(false)};foreground.sealed(true)
    val dir = java.nio.file.Files.createTempDirectory("lab_preview_host").toFile()
    try {
      val cache = java.io.File(dir, "cache")
      check(cache.mkdir())
      val original = java.io.File(dir, "source")
      val bytes = "synthetic-media-A".toByteArray()
      original.writeBytes(bytes)
      val sha = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 255) }
      var used = false
      LabTranscriptPreviewGuard.withVerifiedSnapshot(original, cache, sha, {}) { fd, size ->
        used = true
        check(size == bytes.size.toLong())
        // Mutating external path after binding must not affect the opened copy.
        original.writeText("synthetic-media-B")
        check(fd.readBytes().contentEquals(bytes))
      }
      check(used && cache.listFiles()!!.isEmpty())
      check(original.readText() == "synthetic-media-B")
      used = false
      rejects { LabTranscriptPreviewGuard.withVerifiedSnapshot(original, cache, sha, {}) { _, _ -> used = true } }
      check(!used && cache.listFiles()!!.isEmpty())
      original.writeBytes(bytes)
      var checks = 0
      rejects { LabTranscriptPreviewGuard.withVerifiedSnapshot(original, cache, sha, {
        if (++checks == 3) error("LAB_TRANSCRIPT_CANCELLED_HOLD")
      }) { _, _ -> used = true } }
      check(!used && cache.listFiles()!!.isEmpty() && original.readBytes().contentEquals(bytes))
      rejects { LabTranscriptPreviewGuard.withVerifiedSnapshot(original, cache, sha, {}) { _, _ -> error("player failure") } }
      check(cache.listFiles()!!.isEmpty() && original.readBytes().contentEquals(bytes))
      LabTranscriptPreviewGuard.requireDuration(10000, 11000, 60000, 60000)
      rejects { LabTranscriptPreviewGuard.requireDuration(10000, 11000, 60000, 58000) }
      rejects { LabTranscriptPreviewGuard.requireDuration(10000, 11000, 12000, 10999) }
      LabTranscriptPreviewGuard.requireSeek(10000, 11000, 10000)
      rejects { LabTranscriptPreviewGuard.requireSeek(10000, 11000, 10251) }
      rejects { LabTranscriptPreviewGuard.requireSeek(10000, 10050, 10050) }
      LabTranscriptPreviewGuard.requireReceipt(10000, 11000, 10000, 10500, false)
      LabTranscriptPreviewGuard.requireReceipt(10000, 11000, 10000, 10000, true)
      rejects { LabTranscriptPreviewGuard.requireReceipt(10000, 11000, 10000, 10000, false) }
      rejects { LabTranscriptPreviewGuard.requireReceipt(10000, 11000, 10000, 11251, false) }
      rejects { LabTranscriptPreviewGuard.requireReceipt(10000, 11000, 10000, 9999, true) }
      println("LAB_TRANSCRIPT_NATIVE_BYTE_CLOCK_GUARD_HOST_PASS")
    } finally { dir.deleteRecursively() }
    println("LAB_D_LONG_REAL_MONOTONIC_CLOCK_HOST_PASS")
  }
}
