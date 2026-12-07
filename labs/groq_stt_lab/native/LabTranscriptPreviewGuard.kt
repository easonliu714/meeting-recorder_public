package com.example.meeting_recorder.public_lab_v56.groq_stt_lab

import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import kotlin.math.abs

/** Production byte/clock guard shared by Android and actual JVM regression.
 * Only a unique owned private copy is deleted; original is opened read-only.
 */
internal object LabTranscriptPreviewGuard {
    const val MAX_BYTES = 512L * 1024L * 1024L
    const val MAX_PREVIEW_MS = 10000L
    fun requireDuration(start: Long, end: Long, expected: Long, actual: Long) {
        check(expected in 1..(48L * 3600000L) && start >= 0 &&
            end > start && end <= expected && actual > 0 &&
            end <= actual && abs(actual - expected) <= 1000L) {
            "LAB_TRANSCRIPT_DURATION_HOLD"
        }
    }
    fun requireSeek(start: Long, end: Long, reached: Long) {
        check(reached >= 0 && reached < end && abs(reached - start) <= 250L) {
            "LAB_TRANSCRIPT_SEEK_POSITION_HOLD"
        }
    }
    fun requireReceipt(start: Long, end: Long, reached: Long, position: Long,
                       stopped: Boolean) {
        requireSeek(start, end, reached)
        val stopAt = minOf(end, start + MAX_PREVIEW_MS)
        check(position >= reached && position <= stopAt + 250L &&
            (stopped || position > reached)) {
            "LAB_TRANSCRIPT_PLAYBACK_RECEIPT_HOLD"
        }
    }
    fun <T> withVerifiedSnapshot(original: File, cache: File, sha: String,
        active: () -> Unit, block: (FileInputStream, Long) -> T): T {
        check(Regex("^[a-f0-9]{64}$").matches(sha) && original.isFile &&
            original.length() in 1..MAX_BYTES) { "LAB_TRANSCRIPT_FILE_HOLD" }
        active()
        val snapshot = File.createTempFile("lab_transcript_", ".media", cache)
        try {
            var count = 0L
            val buffer = ByteArray(65536)
            FileInputStream(original).use { input ->
                FileOutputStream(snapshot).use { out ->
                    while (true) {
                        active()
                        val size = input.read(buffer)
                        if (size == -1) break
                        count += size
                        check(count <= MAX_BYTES) { "LAB_TRANSCRIPT_FILE_HOLD" }
                        out.write(buffer, 0, size)
                    }
                    out.fd.sync()
                }
            }
            check(count > 0 && snapshot.length() == count) {
                "LAB_TRANSCRIPT_FILE_HOLD"
            }
            return FileInputStream(snapshot).use { verified ->
                val digest = MessageDigest.getInstance("SHA-256")
                while (true) {
                    active()
                    val size = verified.read(buffer)
                    if (size == -1) break
                    digest.update(buffer, 0, size)
                }
                val actual = digest.digest().joinToString("") {
                    "%02x".format(it.toInt() and 255)
                }
                check(actual == sha) { "LAB_TRANSCRIPT_SHA_HOLD" }
                verified.channel.position(0)
                active()
                block(verified, count)
            }
        } finally {
            check(snapshot.delete() || !snapshot.exists()) {
                "LAB_TRANSCRIPT_CACHE_CLEANUP_HOLD"
            }
        }
    }
}
