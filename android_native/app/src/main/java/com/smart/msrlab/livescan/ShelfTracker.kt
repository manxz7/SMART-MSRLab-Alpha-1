package com.smart.msrlab.livescan

// ============================================================
// ShelfTracker.kt — Jejak produk dari frame ke frame (Live Scan Rak)
// ============================================================
// Port terus dari flutter/lib/services/shelf_tracker.dart (diuji dengan 9 ujian).
//
//   1. Padankan kotak baharu dengan track sedia ada (IoU)
//   2. Beri setiap produk ID tetap supaya label tidak "melompat"
//   3. Tentukan bila produk STABIL → sedia dibaca oleh server
//   4. Ukur pergerakan kamera → tangkap hanya bila telefon diam
//   5. Buang track yang hilang lebih dari [lostAfterMs]
//
// Semua koordinat ternormal (0–1) relatif kepada frame kamera.
// ============================================================

import android.graphics.PointF
import android.graphics.RectF
import kotlin.math.hypot

enum class TrackStatus { PENDING, IDENTIFYING, LABELLED, UNREADABLE }

class ShelfTrack(val id: Int, var box: RectF, val firstSeen: Long) {
    var lastSeen: Long = firstSeen
    var hits = 1
    var status = TrackStatus.PENDING
    var attempts = 0
    var retryAfter = 0L
    var brand = ""
    var product = ""
    var label = ""
    var suggestedVotes = 0
    var cropBytes: ByteArray? = null

    fun area() = box.width() * box.height()
}

class ShelfTracker(
    private val matchIou: Float = 0.3f,
    private val lostAfterMs: Long = 1500,
    private val stableAfterMs: Long = 400,
    private val minHits: Int = 3,
    val minArea: Float = 0.004f,
    private val maxAttempts: Int = 2,
    private val steadyMotion: Float = 0.012f,
) {
    private val tracks = LinkedHashMap<Int, ShelfTrack>()
    private var nextId = 1

    /** Anggaran pergerakan kamera (anjakan pusat kotak ternormal, dilicinkan). */
    var motion = 1f
        private set
    val isSteady get() = motion < steadyMotion

    @Synchronized fun snapshot(): List<ShelfTrack> = tracks.values.toList()

    @Synchronized fun clear() { tracks.clear(); motion = 1f }

    @Synchronized
    fun update(detections: List<RectF>, now: Long) {
        val unmatched = tracks.values.toMutableSet()
        val dets = detections.sortedByDescending { it.width() * it.height() }
        var moveSum = 0f
        var moveCount = 0
        for (d in dets) {
            var best: ShelfTrack? = null
            var bestIou = matchIou
            for (t in unmatched) {
                val v = YoloDetector.iou(t.box, d)
                if (v >= bestIou) { bestIou = v; best = t }
            }
            if (best != null) {
                unmatched.remove(best)
                moveSum += hypot(best.box.centerX() - d.centerX(), best.box.centerY() - d.centerY())
                moveCount++
                // Purata bergerak supaya kotak tidak bergegar
                best.box = RectF(
                    lerp(best.box.left, d.left), lerp(best.box.top, d.top),
                    lerp(best.box.right, d.right), lerp(best.box.bottom, d.bottom),
                )
                best.lastSeen = now
                best.hits++
            } else {
                val t = ShelfTrack(nextId++, RectF(d), now)
                tracks[t.id] = t
            }
        }
        val frameMotion = if (moveCount == 0) 1f else moveSum / moveCount
        motion = motion * 0.5f + frameMotion * 0.5f
        tracks.values.removeAll { now - it.lastSeen > lostAfterMs }
    }

    /** Track stabil yang belum dibaca, terbesar dahulu. */
    @Synchronized
    fun readyToIdentify(now: Long, max: Int = 12): List<ShelfTrack> = tracks.values.filter {
        it.status == TrackStatus.PENDING &&
            it.attempts < maxAttempts &&
            now >= it.retryAfter &&
            now - it.lastSeen <= 300 &&
            now - it.firstSeen >= stableAfterMs &&
            it.hits >= minHits &&
            it.area() >= minArea
    }.sortedByDescending { it.area() }.take(max)

    @Synchronized
    fun markIdentifying(ts: List<ShelfTrack>) = ts.forEach { it.status = TrackStatus.IDENTIFYING; it.attempts++ }

    @Synchronized
    fun markFailed(ts: List<ShelfTrack>, now: Long) = ts.forEach {
        if (tracks.containsKey(it.id)) { it.status = TrackStatus.PENDING; it.retryAfter = now + 3000 }
    }

    @Synchronized
    fun resetForRetry(t: ShelfTrack) { t.status = TrackStatus.PENDING; t.attempts = 0; t.retryAfter = 0 }

    /** Track paling kecil yang mengandungi titik [p] (ternormal) — untuk ketikan. */
    @Synchronized
    fun trackAt(p: PointF): ShelfTrack? =
        tracks.values.filter { it.box.contains(p.x, p.y) }.minByOrNull { it.area() }

    private fun lerp(a: Float, b: Float) = a + (b - a) * 0.6f
}
