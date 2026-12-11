@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.smart.msrlab.livescan

// ============================================================
// LiveScanScreen.kt — FEATURE: Live Scan Rak (realtime), versi Android native
// ============================================================
// Sepadan dengan flutter/lib/screens/live_scan_screen.dart:
//   1. CameraX: pratonton + ImageAnalysis (4:3, ~1280×960)
//   2. YoloDetector (LiteRT, di telefon) cari kotak setiap produk (~15 fps)
//   3. ShelfTracker beri ID tetap + ukur pergerakan kamera
//   4. Bila telefon DIAM → crop produk stabil dari frame analisis (tiada tangkapan
//      foto berasingan) → /identify-shelf (≤12 serentak, 2 kumpulan serentak)
//   5. Tekan MANA-MANA kotak: berlabel → pilih produk; "?" → baca semula / taip brand
//   + Panduan sebelum mula, semakan prestasi telefon, frame dibekukan semasa Jeda.
//
// ⚠️ LESEN: Ultralytics YOLO (AGPL-3.0) + SKU-110K — staging/ujian sahaja.
// ============================================================

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.PointF
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.util.Size
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size as CSize
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.smart.msrlab.ui.components.PickerRequest
import com.smart.msrlab.ui.components.ProductMatchRepo
import com.smart.msrlab.ui.components.ProductPickerHost
import com.smart.msrlab.ui.components.rememberPickerState
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private const val TAG = "LiveScan"
private val Green = Color(0xFF1B7A4B)

// ─────────────────────────────────────────────────────────────────────────────
// Prestasi telefon — dari masa inferens YOLO sebenar (CPU, 4 thread)
// ─────────────────────────────────────────────────────────────────────────────
enum class PerfTier(val label: String) { FAST("Laju"), MEDIUM("Sederhana"), SLOW("Perlahan") }

class DevicePerformance(private val context: Context) {
    companion object {
        // Ambang untuk YOLO11n 640 px di CPU (native guna CPU, bukan GPU seperti Flutter)
        const val FAST_MAX_MS = 80.0
        const val MEDIUM_MAX_MS = 180.0
        private const val WARMUP = 10
        private const val SAMPLES = 30
        fun classify(ms: Double) = when {
            ms <= FAST_MAX_MS -> PerfTier.FAST
            ms <= MEDIUM_MAX_MS -> PerfTier.MEDIUM
            else -> PerfTier.SLOW
        }
    }

    private val sp = context.getSharedPreferences("smart_livescan", Context.MODE_PRIVATE)
    private val samples = ArrayList<Double>()
    private var seen = 0
    var result: PerfTier? = null; private set
    var medianMs: Double? = null; private set

    /** Pulangkan keputusan SEKALI sahaja, bila cukup sampel. */
    @Synchronized fun add(ms: Double): PerfTier? {
        if (result != null || ms <= 0) return null
        if (++seen <= WARMUP) return null
        samples.add(ms)
        if (samples.size < SAMPLES) return null
        medianMs = samples.sorted()[samples.size / 2]
        result = classify(medianMs!!)
        sp.edit().putString("perf_tier", result!!.name).putFloat("perf_ms", medianMs!!.toFloat()).apply()
        return result
    }

    var slowWarned: Boolean
        get() = sp.getBoolean("slow_warned", false)
        set(v) = sp.edit().putBoolean("slow_warned", v).apply()

    var guideSeen: Boolean
        get() = sp.getBoolean("guide_seen", false)
        set(v) = sp.edit().putBoolean("guide_seen", v).apply()
}

// ─────────────────────────────────────────────────────────────────────────────
// Enjin (di luar Compose): kamera → YOLO → tracker → crop → server
// ─────────────────────────────────────────────────────────────────────────────
private class LiveScanEngine(context: Context) {
    val detector = YoloDetector(context)
    val tracker = ShelfTracker()
    val perf = DevicePerformance(context)
    val analysisExecutor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    @Volatile var paused = false
    @Volatile var guideOpen = false
    @Volatile var latestFrame: Bitmap? = null
    var inFlight = 0
    var error by mutableStateOf<String?>(null)
    var modelReady by mutableStateOf(true)
    var tick by mutableIntStateOf(0)
    var onPerfResult: ((PerfTier) -> Unit)? = null
    private var lastAnalysis = 0L

    fun refresh() = main.post { tick++ }

    /** Dipanggil oleh CameraX pada thread analisis. */
    fun onFrame(proxy: ImageProxy) {
        try {
            val now = System.currentTimeMillis()
            if (paused || now - lastAnalysis < 66) return // ~15 fps sudah cukup untuk mata
            lastAnalysis = now
            val raw = proxy.toBitmap()
            val rot = proxy.imageInfo.rotationDegrees
            val upright = if (rot == 0) raw else Bitmap.createBitmap(
                raw, 0, 0, raw.width, raw.height, Matrix().apply { postRotate(rot.toFloat()) }, true)
            val r = detector.detect(upright)
            latestFrame = upright
            tracker.update(r.boxes, now)
            perf.add(r.inferenceMs)?.let { tier ->
                Log.d(TAG, "prestasi telefon: ${tier.label} (${perf.medianMs?.roundToInt()} ms/frame)")
                main.post { onPerfResult?.invoke(tier) }
            }
            refresh()
        } catch (e: Exception) {
            Log.e(TAG, "frame gagal: ${e.message}", e)
        } finally {
            proxy.close()
        }
    }

    /** Hantar produk stabil ke server (dipanggil setiap 250 ms dari Compose). */
    fun maybeIdentify(scope: CoroutineScope) {
        if (inFlight >= 2 || paused || guideOpen) return
        if (!tracker.isSteady) return
        val frame = latestFrame ?: return
        val ready = tracker.readyToIdentify(System.currentTimeMillis())
        if (ready.isEmpty()) return
        inFlight++
        tracker.markIdentifying(ready)
        refresh()
        val boxes = ready.map { RectF(it.box) }
        scope.launch {
            val t0 = System.currentTimeMillis()
            try {
                val crops = withContext(Dispatchers.Default) { boxes.map { cropJpeg(frame, it, 512) } }
                val tCrop = System.currentTimeMillis() - t0
                identify(ready, crops)
                Log.d(TAG, "${ready.size} produk: crop ${tCrop}ms, jumlah ${System.currentTimeMillis() - t0}ms")
                error = null
            } catch (e: Exception) {
                tracker.markFailed(ready, System.currentTimeMillis())
                error = e.message ?: "Gagal hubungi server"
            } finally {
                inFlight--
                refresh()
            }
        }
    }

    suspend fun identify(tracks: List<ShelfTrack>, crops: List<ByteArray>) {
        val items = withContext(Dispatchers.IO) { ProductMatchRepo.identifyShelf(crops) }
        for (item in items) {
            val t = tracks.getOrNull(item.index) ?: continue
            t.cropBytes = crops[item.index]
            if (item.readable) {
                t.status = TrackStatus.LABELLED
                t.brand = item.brand; t.product = item.product; t.label = item.label
                t.suggestedVotes = item.suggested?.votes ?: 0
            } else {
                t.status = TrackStatus.UNREADABLE
            }
        }
    }

    fun close() {
        analysisExecutor.shutdown()
        runCatching { detector.close() }
    }
}

/** Crop kotak ternormal (+12% ruang tepi) dari frame, kecilkan, JPEG. */
private fun cropJpeg(frame: Bitmap, b: RectF, maxSide: Int): ByteArray {
    val padX = b.width() * 0.12f
    val padY = b.height() * 0.12f
    val l = ((b.left - padX).coerceIn(0f, 1f) * frame.width).toInt()
    val t = ((b.top - padY).coerceIn(0f, 1f) * frame.height).toInt()
    val r = ((b.right + padX).coerceIn(0f, 1f) * frame.width).toInt()
    val btm = ((b.bottom + padY).coerceIn(0f, 1f) * frame.height).toInt()
    val w = max(1, r - l); val h = max(1, btm - t)
    var crop = Bitmap.createBitmap(frame, l, t, min(w, frame.width - l), min(h, frame.height - t))
    val longest = max(crop.width, crop.height)
    if (longest > maxSide) {
        val s = maxSide.toFloat() / longest
        crop = Bitmap.createScaledBitmap(crop, (crop.width * s).roundToInt(), (crop.height * s).roundToInt(), true)
    }
    return ByteArrayOutputStream().use { crop.compress(Bitmap.CompressFormat.JPEG, 82, it); it.toByteArray() }
}

// ─────────────────────────────────────────────────────────────────────────────
// Skrin
// ─────────────────────────────────────────────────────────────────────────────
@Composable
fun LiveScanScreen(onBack: () -> Unit, onOpenScanner: () -> Unit) {
    val context = LocalContext.current
    var granted by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
    }
    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it }
    LaunchedEffect(Unit) { if (!granted) permLauncher.launch(Manifest.permission.CAMERA) }

    if (!granted) {
        Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text("Live Scan perlukan akses kamera", color = Color.White)
                Spacer(Modifier.height(12.dp))
                Button(onClick = { permLauncher.launch(Manifest.permission.CAMERA) }) { Text("Benarkan kamera") }
                TextButton(onClick = onBack) { Text("Kembali", color = Color.White) }
            }
        }
        return
    }

    val engine = remember {
        try { LiveScanEngine(context) } catch (e: Exception) { Log.e(TAG, "model gagal", e); null }
    }
    if (engine == null) {
        Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(24.dp)) {
                Text("Model AI Live Scan tidak dapat dimuatkan.", color = Color.White)
                Text("Fail ${YoloDetector.MODEL_ASSET} tiada dalam app.", color = Color.LightGray, fontSize = 12.sp)
                TextButton(onClick = onBack) { Text("Kembali") }
            }
        }
        return
    }
    DisposableEffect(Unit) { onDispose { engine.close() } }

    LiveScanContent(engine, onBack, onOpenScanner)
}

@Composable
private fun LiveScanContent(engine: LiveScanEngine, onBack: () -> Unit, onOpenScanner: () -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()
    val picker = rememberPickerState()
    val density = LocalDensity.current

    var paused by remember { mutableStateOf(false) }
    var frozen by remember { mutableStateOf<Bitmap?>(null) }
    var viewSize by remember { mutableStateOf(CSize.Zero) }
    var showGuide by remember { mutableStateOf(!engine.perf.guideSeen) }
    var showSlowWarning by remember { mutableStateOf(false) }
    var actionFor by remember { mutableStateOf<ShelfTrack?>(null) }
    var typeFor by remember { mutableStateOf<ShelfTrack?>(null) }
    var snack by remember { mutableStateOf<String?>(null) }

    @Suppress("UNUSED_VARIABLE") val tick = engine.tick // langgan kemas kini ~15 kali sesaat
    val tracks = engine.tracker.snapshot()
    engine.guideOpen = showGuide

    LaunchedEffect(Unit) {
        engine.onPerfResult = { tier -> if (tier == PerfTier.SLOW && !engine.perf.slowWarned) showSlowWarning = true }
        while (isActive) { delay(250); engine.maybeIdentify(scope) }
    }
    LaunchedEffect(snack) { if (snack != null) { delay(2500); snack = null } }

    fun setPaused(p: Boolean) {
        paused = p
        engine.paused = p
        frozen = if (p) engine.latestFrame else null
        if (!p) engine.tracker.clear()
        engine.refresh()
    }

    // ── Pemetaan frame ↔ skrin ("aspect fill", sama seperti PreviewView FILL_CENTER)
    val frame = frozen ?: engine.latestFrame
    val fw = frame?.width?.toFloat() ?: 3f
    val fh = frame?.height?.toFloat() ?: 4f
    val scale = if (viewSize == CSize.Zero) 1f else max(viewSize.width / fw, viewSize.height / fh)
    val ox = (viewSize.width - fw * scale) / 2f
    val oy = (viewSize.height - fh * scale) / 2f
    fun toView(b: RectF) = RectF(ox + b.left * fw * scale, oy + b.top * fh * scale, ox + b.right * fw * scale, oy + b.bottom * fh * scale)
    fun fromView(p: Offset) = PointF((p.x - ox) / (fw * scale), (p.y - oy) / (fh * scale))

    fun openPicker(t: ShelfTrack, brand: String = t.brand, product: String = t.product) {
        picker.open(PickerRequest(brand = brand, product = product, source = "live_scan", image = t.cropBytes))
    }

    fun onTap(p: Offset) {
        val t = engine.tracker.trackAt(fromView(p)) ?: return
        if (!paused) setPaused(true)
        when (t.status) {
            TrackStatus.LABELLED -> openPicker(t)
            TrackStatus.IDENTIFYING -> snack = "Produk ini sedang dibaca — tunggu sebentar"
            else -> actionFor = t
        }
    }

    fun retry(t: ShelfTrack) {
        val f = frozen ?: engine.latestFrame
        engine.tracker.resetForRetry(t)
        engine.tracker.markIdentifying(listOf(t))
        engine.refresh()
        snack = "Membaca semula…"
        scope.launch {
            try {
                val crop = if (f != null) withContext(Dispatchers.Default) { cropJpeg(f, t.box, 1024) } else t.cropBytes
                    ?: throw Exception("Tiada gambar — tekan Sambung imbas dan cuba lagi")
                engine.identify(listOf(t), listOf(crop))
                if (t.status == TrackStatus.IDENTIFYING) t.status = TrackStatus.UNREADABLE
            } catch (e: Exception) {
                t.status = TrackStatus.UNREADABLE
                snack = e.message
            }
            engine.refresh()
            if (t.status == TrackStatus.LABELLED) openPicker(t)
            else snack = "Masih tidak dapat dibaca. Taip nama brand, atau dekatkan kamera."
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black).onSizeChanged { viewSize = CSize(it.width.toFloat(), it.height.toFloat()) }) {
        // ── Kamera ────────────────────────────────────────────────────────────
        AndroidView(
            modifier = Modifier.fillMaxSize(),
            factory = { ctx ->
                val previewView = PreviewView(ctx).apply {
                    scaleType = PreviewView.ScaleType.FILL_CENTER
                    implementationMode = PreviewView.ImplementationMode.COMPATIBLE
                }
                val providerFuture = ProcessCameraProvider.getInstance(ctx)
                providerFuture.addListener({
                    val provider = providerFuture.get()
                    val selector = ResolutionSelector.Builder()
                        .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
                        .setResolutionStrategy(ResolutionStrategy(Size(1280, 960),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                        .build()
                    val preview = Preview.Builder().setResolutionSelector(
                        ResolutionSelector.Builder().setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY).build()
                    ).build().also { it.setSurfaceProvider(previewView.surfaceProvider) }
                    val analysis = ImageAnalysis.Builder()
                        .setResolutionSelector(selector)
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
                        .build().also { it.setAnalyzer(engine.analysisExecutor, engine::onFrame) }
                    try {
                        provider.unbindAll()
                        provider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis)
                    } catch (e: Exception) {
                        engine.error = "Kamera gagal dibuka: ${e.message}"
                    }
                }, ContextCompat.getMainExecutor(ctx))
                previewView
            },
        )

        // Frame dibekukan semasa Jeda — kotak sentiasa tepat pada produk
        frozen?.let {
            Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        }

        // ── Kotak (ketik mana-mana kotak) ────────────────────────────────────
        Canvas(Modifier.fillMaxSize().pointerInput(paused, scale, ox, oy) { detectTapGestures { onTap(it) } }) {
            for (t in tracks) {
                val r = toView(t.box)
                val tooSmall = t.area() < engine.tracker.minArea
                val color = when (t.status) {
                    TrackStatus.PENDING -> if (tooSmall) Color.White.copy(alpha = 0.38f) else Color.White
                    TrackStatus.IDENTIFYING -> Color(0xFFFFD740)
                    TrackStatus.LABELLED -> Color(0xFF42A5F5)
                    TrackStatus.UNREADABLE -> Color(0xFFBDBDBD)
                }
                val width = if (t.status == TrackStatus.LABELLED || t.status == TrackStatus.IDENTIFYING) 6f else if (tooSmall) 2f else 4f
                drawRect(color, Offset(r.left, r.top), CSize(r.width(), r.height()), style = Stroke(width))
                if (t.status == TrackStatus.UNREADABLE && r.width() > 60) {
                    drawCircle(Color(0xFFBDBDBD), radius = 14f, center = Offset(r.centerX(), r.centerY()))
                }
            }
        }

        // ── Label (juga boleh ditekan) ───────────────────────────────────────
        for (t in tracks.filter { it.status == TrackStatus.LABELLED }) {
            val r = toView(t.box)
            val x = r.left.coerceIn(8f, max(8f, viewSize.width - with(density) { 170.dp.toPx() }))
            val y = (r.top - with(density) { 30.dp.toPx() }).coerceAtLeast(8f)
            Row(
                Modifier.offset { IntOffset(x.roundToInt(), y.roundToInt()) }
                    .widthIn(max = 170.dp)
                    .background(if (t.suggestedVotes > 0) Green else Color(0xFF1565C0), RoundedCornerShape(8.dp))
                    .clickable { if (!paused) setPaused(true); openPicker(t) }
                    .padding(horizontal = 8.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (t.suggestedVotes > 0) Icon(Icons.Default.Groups, null, tint = Color.White, modifier = Modifier.size(14.dp))
                Text(t.label, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }

        // ── Bar atas ─────────────────────────────────────────────────────────
        Row(Modifier.fillMaxWidth().statusBarsPadding().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack, colors = IconButtonDefaults.iconButtonColors(containerColor = Color.Black.copy(alpha = 0.45f))) {
                Icon(Icons.Default.Close, "Tutup", tint = Color.White)
            }
            Spacer(Modifier.width(8.dp))
            Text(
                statusText(tracks, paused, engine),
                color = Color.White, fontSize = 13.sp, maxLines = 3,
                modifier = Modifier.weight(1f).background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(20.dp))
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            )
            Spacer(Modifier.width(8.dp))
            IconButton(onClick = { showGuide = true }, colors = IconButtonDefaults.iconButtonColors(containerColor = Color.Black.copy(alpha = 0.45f))) {
                Icon(Icons.Default.HelpOutline, "Panduan", tint = Color.White)
            }
        }

        // ── Bar bawah ────────────────────────────────────────────────────────
        Column(Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            (snack ?: engine.error)?.let {
                Text(it, color = Color.White, fontSize = 12.sp, modifier = Modifier.padding(bottom = 10.dp)
                    .background(if (snack != null) Color.Black.copy(alpha = 0.7f) else Color(0xE6C62828), RoundedCornerShape(8.dp))
                    .padding(8.dp))
            }
            Button(
                onClick = { setPaused(!paused) },
                colors = ButtonDefaults.buttonColors(containerColor = if (paused) Green else Color.Black.copy(alpha = 0.85f)),
            ) {
                Icon(if (paused) Icons.Default.PlayArrow else Icons.Default.Pause, null)
                Spacer(Modifier.width(6.dp))
                Text(if (paused) "Sambung imbas" else "Jeda untuk pilih produk")
            }
        }
    }

    ProductPickerHost(picker)

    // ── Panduan ──────────────────────────────────────────────────────────────
    if (showGuide) {
        LiveScanGuide(
            tier = engine.perf.result,
            initialDontShow = engine.perf.guideSeen,
            onStart = { dontShow -> engine.perf.guideSeen = dontShow; showGuide = false },
            onUseScanProduct = { dontShow -> engine.perf.guideSeen = dontShow; showGuide = false; onOpenScanner() },
        )
    }

    // ── Amaran telefon perlahan ──────────────────────────────────────────────
    if (showSlowWarning) {
        AlertDialog(
            onDismissRequest = { showSlowWarning = false; engine.perf.slowWarned = true },
            icon = { Icon(Icons.Default.Speed, null, tint = Color(0xFFE65100)) },
            title = { Text("Telefon agak perlahan untuk Live Scan") },
            text = {
                Text("Telefon ini memproses setiap frame dalam ~${engine.perf.medianMs?.roundToInt()} ms " +
                    "(telefon flagship: di bawah ${DevicePerformance.FAST_MAX_MS.roundToInt()} ms). Live Scan masih " +
                    "boleh digunakan tetapi mungkin tersekat-sekat.\n\nUntuk pengalaman lebih lancar, guna " +
                    "Scan Product: ambil gambar satu produk dari dekat.")
            },
            confirmButton = {
                Button(onClick = { showSlowWarning = false; engine.perf.slowWarned = true; onOpenScanner() }) { Text("Guna Scan Product") }
            },
            dismissButton = {
                TextButton(onClick = { showSlowWarning = false; engine.perf.slowWarned = true }) { Text("Teruskan Live Scan") }
            },
        )
    }

    // ── Pilihan untuk kotak "?" / belum dibaca ──────────────────────────────
    actionFor?.let { t ->
        AlertDialog(
            onDismissRequest = { actionFor = null },
            title = { Text(if (t.status == TrackStatus.UNREADABLE) "Nama produk ini tidak dapat dibaca" else "Produk ini belum dibaca") },
            text = {
                Column {
                    Text("Gambar mungkin kabur atau terlalu kecil.", fontSize = 13.sp, color = Color.Gray)
                    Spacer(Modifier.height(8.dp))
                    ActionRow(Icons.Default.Refresh, "Baca semula (gambar lebih tajam)") { actionFor = null; retry(t) }
                    ActionRow(Icons.Default.Keyboard, "Taip nama brand") { actionFor = null; typeFor = t }
                    ActionRow(Icons.Default.DocumentScanner, "Imbas satu produk dari dekat (Scan Product)") { actionFor = null; onOpenScanner() }
                }
            },
            confirmButton = { TextButton(onClick = { actionFor = null }) { Text("Tutup") } },
        )
    }
    typeFor?.let { t ->
        var text by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { typeFor = null },
            title = { Text("Nama brand pada pembungkusan") },
            text = {
                OutlinedTextField(value = text, onValueChange = { text = it }, singleLine = true,
                    placeholder = { Text("cth. Gardenia, Lipton, Milo") })
            },
            confirmButton = {
                Button(onClick = { typeFor = null; if (text.isNotBlank()) openPicker(t, text.trim(), "") }) { Text("Cari") }
            },
            dismissButton = { TextButton(onClick = { typeFor = null }) { Text("Batal") } },
        )
    }
}

@Composable
private fun ActionRow(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null)
        Spacer(Modifier.width(12.dp))
        Text(text)
    }
}

private fun statusText(tracks: List<ShelfTrack>, paused: Boolean, engine: LiveScanEngine): String {
    val labelled = tracks.count { it.status == TrackStatus.LABELLED }
    val reading = tracks.count { it.status == TrackStatus.IDENTIFYING }
    val unreadable = tracks.count { it.status == TrackStatus.UNREADABLE }
    if (paused) return if (tracks.isEmpty()) "Dijeda — tekan \"Sambung imbas\"" else "Dijeda — tekan mana-mana kotak untuk semak status halal"
    if (tracks.isEmpty()) return "Halakan kamera ke rak produk"
    if (tracks.size <= 2) return "Nampakkan 1–2 tingkat rak (jarak 30–50 cm) · untuk satu produk, guna Scan Product"
    val parts = mutableListOf("${tracks.size} produk")
    if (labelled > 0) parts += "$labelled dikenal pasti"
    if (reading > 0) parts += "membaca $reading…"
    if (unreadable > 0) parts += "$unreadable kabur — tekan kotak"
    if (!engine.tracker.isSteady && reading == 0) parts += "pegang telefon diam"
    if (engine.perf.result == PerfTier.SLOW) parts += "telefon perlahan"
    return parts.joinToString(" · ")
}

// ─────────────────────────────────────────────────────────────────────────────
// Panduan pengguna sebelum mengimbas
// ─────────────────────────────────────────────────────────────────────────────
@Composable
private fun LiveScanGuide(
    tier: PerfTier?,
    initialDontShow: Boolean,
    onStart: (Boolean) -> Unit,
    onUseScanProduct: (Boolean) -> Unit,
) {
    var dontShow by remember { mutableStateOf(initialDontShow) }
    ModalBottomSheet(onDismissRequest = { onStart(dontShow) }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)) {
            Text("Cara guna Live Scan Rak", fontSize = 20.sp, fontWeight = FontWeight.Bold)
            Text("Ikut langkah ini supaya nama produk dikesan dengan cepat dan tepat.", color = Color.Gray)
            Spacer(Modifier.height(16.dp))
            GuideStep(Icons.Default.Straighten, "Jarak 30–50 cm dari rak",
                "Cukup dekat supaya NAMA BRAND pada bungkusan jelas dibaca. Nampak 1–2 tingkat rak sahaja, bukan seluruh lorong.")
            GuideStep(Icons.Default.PanTool, "Pegang telefon diam 2–3 saat",
                "Kotak putih → kuning (sedang dibaca) → biru dengan nama produk. Jangan gerakkan telefon sehingga nama keluar.")
            GuideStep(Icons.Default.WbSunny, "Cahaya cukup, elak silau",
                "Pantulan lampu pada plastik bungkusan menyukarkan bacaan. Condongkan sedikit telefon jika ada silau.")
            GuideStep(Icons.Default.TouchApp, "Tekan \"Jeda\", kemudian tekan nama produk",
                "Pilih produk yang betul dari senarai JAKIM untuk melihat status halal. Kotak \"?\" pun boleh ditekan untuk baca semula.")
            GuideStep(Icons.Default.DocumentScanner, "Satu produk sahaja? Guna Scan Product",
                "Scan Product lebih tepat untuk satu produk dari dekat, dan lebih sesuai untuk telefon yang perlahan.")
            if (tier == PerfTier.SLOW) {
                Text("Telefon ini dikesan agak perlahan untuk Live Scan. Scan Product disyorkan untuk pengalaman yang lebih lancar.",
                    fontSize = 12.sp, modifier = Modifier.background(Color(0xFFFFF3E0), RoundedCornerShape(10.dp)).padding(10.dp))
            }
            Row(Modifier.fillMaxWidth().clickable { dontShow = !dontShow }, verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = dontShow, onCheckedChange = { dontShow = it })
                Text("Jangan tunjuk panduan ini lagi")
            }
            Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(onClick = { onUseScanProduct(dontShow) }, modifier = Modifier.weight(1f)) { Text("Guna Scan Product") }
                Button(onClick = { onStart(dontShow) }, modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(containerColor = Green)) { Text("Mula imbas") }
            }
            Spacer(Modifier.navigationBarsPadding())
        }
    }
}

@Composable
private fun GuideStep(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, body: String) {
    Row(Modifier.padding(bottom = 14.dp)) {
        Box(Modifier.size(40.dp).background(Green.copy(alpha = 0.1f), RoundedCornerShape(20.dp)), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = Green)
        }
        Spacer(Modifier.width(12.dp))
        Column {
            Text(title, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Text(body, fontSize = 13.sp, color = Color.DarkGray)
        }
    }
}
