package com.smart.msrlab.livescan

// ============================================================
// YoloDetector.kt — YOLO11n (SKU-110K) di telefon untuk Live Scan Rak
// ============================================================
// Model: assets/shelf_yolo11n.tflite (1 kelas: "objek di rak"), input 640×640.
// Fail model TIDAK dalam Git — lihat flutter/assets/models/README.md.
//
// Langkah setiap frame:
//   1. Letterbox: kecilkan frame supaya muat 640×640 dan isi tepi dengan kelabu
//      (cara model dilatih) — tidak meregangkan gambar
//   2. Jalankan model (LiteRT, CPU + XNNPACK)
//   3. Tafsir output [1, 5, 8400] → kotak + keyakinan, buang kotak bertindih (NMS)
//   4. Pulangkan kotak TERNORMAL (0–1) relatif kepada frame asal
//
// ⚠️ LESEN: Ultralytics YOLO (AGPL-3.0) + SKU-110K — staging/ujian sahaja.
// ============================================================

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import org.tensorflow.lite.Interpreter
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel

class YoloDetector(context: Context, threads: Int = 4) : AutoCloseable {

    data class Result(val boxes: List<RectF>, val inferenceMs: Double)

    private val interpreter: Interpreter
    private val inputSize: Int
    private val nchw: Boolean
    private val outShape: IntArray
    private val input: ByteBuffer
    private val pixels: IntArray
    private val letterbox: Bitmap
    private val canvas: Canvas
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)

    var confidence = 0.35f
    var iouThreshold = 0.5f
    var maxDetections = 120

    init {
        val fd = context.assets.openFd(MODEL_ASSET)
        val model = FileInputStream(fd.fileDescriptor).channel.use {
            it.map(FileChannel.MapMode.READ_ONLY, fd.startOffset, fd.declaredLength)
        }
        interpreter = Interpreter(model, Interpreter.Options().setNumThreads(threads))
        val inShape = interpreter.getInputTensor(0).shape() // [1,640,640,3] atau [1,3,640,640]
        nchw = inShape.size == 4 && inShape[1] == 3
        inputSize = if (nchw) inShape[2] else inShape[1]
        outShape = interpreter.getOutputTensor(0).shape()   // [1,5,N] atau [1,N,5]
        input = ByteBuffer.allocateDirect(4 * inputSize * inputSize * 3).order(ByteOrder.nativeOrder())
        pixels = IntArray(inputSize * inputSize)
        letterbox = Bitmap.createBitmap(inputSize, inputSize, Bitmap.Config.ARGB_8888)
        canvas = Canvas(letterbox)
    }

    /** Kesan produk dalam [frame] (sudah tegak). Bukan thread-safe — panggil dari satu thread. */
    fun detect(frame: Bitmap): Result {
        // 1) Letterbox
        val scale = minOf(inputSize.toFloat() / frame.width, inputSize.toFloat() / frame.height)
        val dw = frame.width * scale
        val dh = frame.height * scale
        val padX = (inputSize - dw) / 2f
        val padY = (inputSize - dh) / 2f
        canvas.drawColor(Color.rgb(114, 114, 114))
        canvas.drawBitmap(frame, null, RectF(padX, padY, padX + dw, padY + dh), paint)
        letterbox.getPixels(pixels, 0, inputSize, 0, 0, inputSize, inputSize)

        input.rewind()
        if (nchw) {
            for (c in 0 until 3) for (p in pixels) {
                val v = when (c) { 0 -> (p shr 16) and 0xFF; 1 -> (p shr 8) and 0xFF; else -> p and 0xFF }
                input.putFloat(v / 255f)
            }
        } else {
            for (p in pixels) {
                input.putFloat(((p shr 16) and 0xFF) / 255f)
                input.putFloat(((p shr 8) and 0xFF) / 255f)
                input.putFloat((p and 0xFF) / 255f)
            }
        }
        input.rewind()

        // 2) Model
        val channelsFirst = outShape[1] < outShape[2]       // [1,5,N]
        val n = if (channelsFirst) outShape[2] else outShape[1]
        val ch = if (channelsFirst) outShape[1] else outShape[2]
        val output = if (channelsFirst) Array(1) { Array(ch) { FloatArray(n) } } else Array(1) { Array(n) { FloatArray(ch) } }
        val t0 = System.nanoTime()
        interpreter.run(input, output)
        val ms = (System.nanoTime() - t0) / 1e6

        // 3) Tafsir: (cx, cy, w, h, skor kelas...)
        @Suppress("UNCHECKED_CAST")
        fun v(i: Int, c: Int): Float = if (channelsFirst) (output as Array<Array<FloatArray>>)[0][c][i]
                                        else (output as Array<Array<FloatArray>>)[0][i][c]
        // Eksport Ultralytics TFLite biasanya memberi koordinat ternormal (0–1);
        // jika dalam piksel, bahagikan dengan saiz input.
        var maxCoord = 0f
        for (i in 0 until minOf(n, 200)) maxCoord = maxOf(maxCoord, v(i, 0), v(i, 1))
        val coordScale = if (maxCoord > 2f) 1f else inputSize.toFloat()

        val cand = ArrayList<Pair<RectF, Float>>()
        for (i in 0 until n) {
            var score = 0f
            for (c in 4 until ch) score = maxOf(score, v(i, c))
            if (score < confidence) continue
            val cx = v(i, 0) * coordScale; val cy = v(i, 1) * coordScale
            val w = v(i, 2) * coordScale; val h = v(i, 3) * coordScale
            // letterbox → frame ternormal
            val l = ((cx - w / 2 - padX) / dw).coerceIn(0f, 1f)
            val t = ((cy - h / 2 - padY) / dh).coerceIn(0f, 1f)
            val r = ((cx + w / 2 - padX) / dw).coerceIn(0f, 1f)
            val b = ((cy + h / 2 - padY) / dh).coerceIn(0f, 1f)
            if (r - l > 0.005f && b - t > 0.005f) cand.add(RectF(l, t, r, b) to score)
        }

        // 4) NMS
        cand.sortByDescending { it.second }
        val keep = ArrayList<RectF>()
        for ((box, _) in cand) {
            if (keep.size >= maxDetections) break
            if (keep.none { iou(it, box) > iouThreshold }) keep.add(box)
        }
        return Result(keep, ms)
    }

    override fun close() = interpreter.close()

    companion object {
        const val MODEL_ASSET = "shelf_yolo11n.tflite"

        fun iou(a: RectF, b: RectF): Float {
            val iw = minOf(a.right, b.right) - maxOf(a.left, b.left)
            val ih = minOf(a.bottom, b.bottom) - maxOf(a.top, b.top)
            if (iw <= 0 || ih <= 0) return 0f
            val inter = iw * ih
            val union = a.width() * a.height() + b.width() * b.height() - inter
            return if (union <= 0) 0f else inter / union
        }
    }
}
