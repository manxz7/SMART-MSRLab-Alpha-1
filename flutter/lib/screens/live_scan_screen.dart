// ============================================================
// live_scan_screen.dart — FEATURE: Live Scan Rak (realtime)
// ============================================================
// Halakan kamera ke rak — tiada butang snap:
//   1. YOLO (di telefon) cari kotak setiap produk (dihadkan 15 fps)
//   2. ShelfTracker beri setiap produk ID tetap & ukur pergerakan kamera
//   3. Bila telefon DIAM dan ada produk stabil → app tangkap frame sendiri →
//      crop (thread latar belakang) → /identify-shelf (≤12 serentak)
//   4. Nama melekat pada kotak. Tekan MANA-MANA kotak:
//        • berlabel  → "Produk mana yang anda lihat?" (module dikongsi)
//        • kelabu    → Baca semula (crop lebih tajam) / Taip nama brand
//
// Prestasi: hanya lapisan kotak dilukis semula (ValueNotifier), bukan paparan
// kamera; crop + JPEG dalam isolate; tangkapan hanya bila telefon diam.
//
// Model: YOLO11n dilatih dengan SKU-110K (rak kedai padat) — paling tepat bila
// seluruh rak kelihatan, lemah untuk satu produk besar dari dekat.
//   Android: assets/models/shelf_yolo11n.tflite
//   iOS:     assets/models/shelf_yolo11n.mlpackage.zip
//
// ⚠️ LESEN: Ultralytics YOLO (AGPL-3.0) dan model SKU-110K (lesen dataset penyelidikan)
// HANYA untuk staging/ujian dalaman. Sebelum dijual kepada client: beli lesen
// Enterprise Ultralytics ATAU tukar ke model berlesen komersial (cth. RF-DETR, Apache-2.0).
// ============================================================

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

import '../services/frame_cropper.dart';
import '../services/product_match_service.dart';
import '../services/shelf_tracker.dart';
import '../widgets/live_scan_guide.dart';
import '../widgets/product_picker_sheet.dart';
import 'scanner_screen.dart';

class LiveScanScreen extends StatefulWidget {
  const LiveScanScreen({super.key});

  @override
  State<LiveScanScreen> createState() => _LiveScanScreenState();
}

class _LiveScanScreenState extends State<LiveScanScreen> {
  static String get _modelPath => Platform.isIOS
      ? 'assets/models/shelf_yolo11n.mlpackage.zip'
      : 'assets/models/shelf_yolo11n.tflite';

  /// Kemas kini lapisan kotak paling kerap setiap 66 ms (~15 kali sesaat)
  static const _minUpdateGap = Duration(milliseconds: 66);

  final _controller = YOLOViewController();
  final _tracker = ShelfTracker();

  /// Ukur prestasi telefon dari masa inferens YOLO sebenar.
  final _perf = DevicePerformance();

  /// Panduan sedang dipaparkan — jangan hantar crop ke server lagi.
  bool _guideOpen = false;

  /// Dinaikkan setiap kali lapisan atas perlu dilukis semula. Paparan kamera
  /// (YOLOView) TIDAK dibina semula — ini punca utama lag sebelum ini.
  final _repaint = ValueNotifier<int>(0);

  late final Widget _cameraView;
  Timer? _identifyTimer;
  DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  bool _paused = false;

  /// Bilangan kumpulan yang sedang dibaca. Dua kumpulan serentak: kumpulan
  /// seterusnya tidak perlu menunggu jawapan server untuk kumpulan sebelumnya.
  int _inFlight = 0;
  static const _maxInFlight = 2;
  bool _modelReady = false;
  String? _error;

  /// Frame yang ditangkap sebaik sebelum jeda — untuk "Baca semula" semasa dijeda.
  Uint8List? _pausedFrame;

  /// Saiz gambar kamera yang YOLO analisis (boundingBox ÷ normalizedBox).
  Size? _imageSize;

  /// Saiz paparan kamera di skrin (piksel logik)
  Size _viewSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _controller.setShowOverlays(false); // kita lukis kotak + label sendiri
    _cameraView = YOLOView(
      modelPath: _modelPath,
      task: YOLOTask.detect,
      controller: _controller,
      confidenceThreshold: 0.35,
      streamingConfig: const YOLOStreamingConfig(
        includeClassifications: false,
        includeProcessingTimeMs: true, // diperlukan untuk semakan prestasi telefon
        includeFps: true,
        maxFPS: 15,
      ),
      onResult: _onResult,
      onPerformanceMetrics: _onPerformance,
      onModelLoad: (_, __) {
        _modelReady = true;
        _refresh();
      },
      onModelError: (e, _, __) {
        _error = 'Model gagal dimuatkan: $e';
        _refresh();
      },
    );
    _identifyTimer = Timer.periodic(const Duration(milliseconds: 250), (_) => _maybeIdentify());
    WidgetsBinding.instance.addPostFrameCallback((_) => _showGuide());
  }

  @override
  void dispose() {
    _identifyTimer?.cancel();
    _repaint.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) _repaint.value++;
  }

  // ── 0. Panduan & prestasi telefon ─────────────────────────────────────────
  Future<void> _showGuide({bool force = false}) async {
    _guideOpen = true;
    final choice = await showLiveScanGuide(context, force: force);
    _guideOpen = false;
    if (!mounted) return;
    if (choice == GuideChoice.useScanProduct) _switchToScanProduct();
  }

  void _switchToScanProduct() {
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const ScannerScreen()));
  }

  void _onPerformance(YOLOPerformanceMetrics m) {
    final tier = _perf.add(m.inferenceMs > 0 ? m.inferenceMs : m.processingTimeMs);
    if (tier == null) return;
    debugPrint('[LiveScan] prestasi telefon: ${DevicePerformance.label(tier)} '
        '(${_perf.medianMs?.toStringAsFixed(0)} ms/frame)');
    _refresh();
    if (tier == PerfTier.slow && !DevicePerformance.slowWarned && mounted) _warnSlowPhone();
  }

  Future<void> _warnSlowPhone() async {
    DevicePerformance.slowWarned = true;
    final useScan = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(Icons.speed_rounded, color: Colors.orange.shade800),
        title: const Text('Telefon agak perlahan untuk Live Scan'),
        content: Text(
          'Telefon ini memproses setiap frame dalam ~${_perf.medianMs?.toStringAsFixed(0)} ms '
          '(telefon flagship: di bawah ${DevicePerformance.fastMaxMs.toStringAsFixed(0)} ms). '
          'Live Scan masih boleh digunakan tetapi mungkin tersekat-sekat.\n\n'
          'Untuk pengalaman lebih lancar, guna Scan Product: ambil gambar satu produk dari dekat.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Teruskan Live Scan')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guna Scan Product')),
        ],
      ),
    );
    if (useScan == true && mounted) _switchToScanProduct();
  }

  // ── 1. Hasil YOLO ──────────────────────────────────────────────────────────
  void _onResult(List<YOLOResult> results) {
    if (_paused || !mounted) return;
    final now = DateTime.now();
    if (now.difference(_lastUpdate) < _minUpdateGap) return;
    _lastUpdate = now;
    for (final r in results) {
      final nb = r.normalizedBox;
      if (nb.width > 0.02 && nb.height > 0.02 && r.boundingBox.width > 0) {
        _imageSize = Size(r.boundingBox.width / nb.width, r.boundingBox.height / nb.height);
        break;
      }
    }
    _tracker.update(results.map((r) => r.normalizedBox).toList(), now);
    _refresh();
  }

  // ── 2. Tangkap + baca produk yang stabil (hanya bila telefon diam) ────────
  Future<void> _maybeIdentify() async {
    if (_inFlight >= _maxInFlight || _paused || _guideOpen || !_modelReady || !mounted) return;
    if (!_tracker.isSteady) return; // tangkapan semasa bergerak = kabur + lag
    final ready = _tracker.readyToIdentify(DateTime.now());
    if (ready.isEmpty) return;

    _inFlight++;
    _tracker.markIdentifying(ready);
    _refresh();
    final boxes = ready.map((t) => t.box).toList();
    final sw = Stopwatch()..start();
    try {
      final frame = await _captureFrame();
      final tCapture = sw.elapsedMilliseconds;
      final crops = await FrameCropper.crop(frame, (fw, fh) => _boxesForFrame(boxes, fw, fh));
      final tCrop = sw.elapsedMilliseconds;
      await _identify(ready, crops);
      // Ukuran masa sebenar setiap langkah (adb logcat | grep LiveScan)
      debugPrint('[LiveScan] ${ready.length} produk: tangkap ${tCapture}ms, '
          'crop ${tCrop - tCapture}ms, server ${sw.elapsedMilliseconds - tCrop}ms, '
          'jumlah ${sw.elapsedMilliseconds}ms');
      _error = null;
    } catch (e) {
      _tracker.markFailed(ready, DateTime.now());
      _error = e.toString().replaceFirst('Exception: ', '');
    } finally {
      _inFlight--;
      _refresh();
    }
  }

  /// Android: frame PRATONTON (resolusi skrin, serta-merta, tiada pengatup).
  /// iOS: snapshot video tanpa overlay (memang laju di iOS).
  /// Jika gagal, guna foto penuh sebagai sandaran.
  Future<Uint8List> _captureFrame() async {
    Uint8List? frame;
    try {
      frame = Platform.isAndroid
          ? await _controller.captureFrame()
          : await _controller.capturePhoto(withOverlays: false);
    } catch (_) {
      frame = null;
    }
    if (frame == null || frame.isEmpty) {
      frame = await _controller.capturePhoto(withOverlays: false);
    }
    if (frame == null || frame.isEmpty) throw Exception('Gagal tangkap frame');
    return frame;
  }

  /// Hantar crop yang sah ke server; padankan jawapan kembali ke track asal.
  Future<void> _identify(List<ShelfTrack> tracks, List<Uint8List> crops) async {
    final sendTracks = <ShelfTrack>[];
    final sendCrops = <Uint8List>[];
    for (var i = 0; i < crops.length && i < tracks.length; i++) {
      if (crops[i].isNotEmpty) {
        sendTracks.add(tracks[i]);
        sendCrops.add(crops[i]);
      } else {
        tracks[i].status = TrackStatus.unreadable;
      }
    }
    if (sendCrops.isEmpty) return;
    final items = await ProductMatchService.identifyShelf(sendCrops);
    for (final item in items) {
      if (item.index >= 0 && item.index < sendTracks.length) {
        _tracker.applyResult(sendTracks[item.index], item, sendCrops[item.index]);
      }
    }
  }

  /// Kotak YOLO ternormal relatif kepada GAMBAR KAMERA. Jika frame yang ditangkap
  /// mempunyai nisbah berbeza (sesetengah telefon Android pulangkan tangkapan
  /// skrin paparan, bukan frame asal), tukar ke koordinat paparan.
  List<Rect> _boxesForFrame(List<Rect> boxes, double fw, double fh) {
    final img = _imageSize;
    if (img == null || _viewSize.isEmpty) return boxes;
    final frameAspect = fw / fh;
    if ((frameAspect - img.width / img.height).abs() < 0.05) return boxes;
    if ((frameAspect - _viewSize.width / _viewSize.height).abs() < 0.05) {
      return boxes.map((b) {
        final v = _toView(b);
        return Rect.fromLTRB(v.left / _viewSize.width, v.top / _viewSize.height,
            v.right / _viewSize.width, v.bottom / _viewSize.height);
      }).toList();
    }
    // Nisbah tidak sepadan dengan gambar YOLO mahupun paparan (cth. frame
    // terputar). Lebih baik gagal dengan jelas daripada menghantar crop kawasan
    // yang salah — itu menjadikan semua kotak "?" tanpa sebab yang kelihatan.
    throw Exception('Frame kamera ${fw.round()}×${fh.round()} tidak sepadan dengan '
        'gambar YOLO ${img.width.round()}×${img.height.round()}');
  }

  /// Paparan kamera memenuhi skrin secara "aspect fill" (dipotong di tepi).
  ({double scale, double ox, double oy, double dw, double dh}) _fill() {
    final img = _imageSize ?? _viewSize;
    final scale = math.max(_viewSize.width / img.width, _viewSize.height / img.height);
    final dw = img.width * scale;
    final dh = img.height * scale;
    return (scale: scale, ox: (_viewSize.width - dw) / 2, oy: (_viewSize.height - dh) / 2, dw: dw, dh: dh);
  }

  /// Kotak ternormal → kedudukan di skrin
  Rect _toView(Rect nb) {
    if (_viewSize.isEmpty) return Rect.zero;
    final f = _fill();
    return Rect.fromLTRB(f.ox + nb.left * f.dw, f.oy + nb.top * f.dh, f.ox + nb.right * f.dw, f.oy + nb.bottom * f.dh);
  }

  /// Titik di skrin → koordinat ternormal (untuk ketikan)
  Offset _fromView(Offset p) {
    final f = _fill();
    return Offset((p.dx - f.ox) / f.dw, (p.dy - f.oy) / f.dh);
  }

  // ── 3. Jeda / sambung ─────────────────────────────────────────────────────
  Future<void> _togglePause() async {
    if (_paused) {
      _paused = false;
      _pausedFrame = null;
      _tracker.clear();
      _refresh();
      await _controller.resume();
      return;
    }
    _paused = true;
    _refresh();
    // Simpan frame semasa supaya kotak kelabu boleh "Baca semula" semasa dijeda
    try {
      _pausedFrame = await _controller.capturePhoto(withOverlays: false);
    } catch (_) {
      _pausedFrame = null;
    }
    await _controller.pause();
    _refresh();
  }

  // ── 4. Ketik kotak ────────────────────────────────────────────────────────
  Future<void> _onTapAt(Offset viewPoint) async {
    final t = _tracker.trackAt(_fromView(viewPoint));
    if (t == null) return;
    if (!_paused) await _togglePause(); // bekukan supaya mudah memilih
    if (!mounted) return;

    if (t.status == TrackStatus.labelled) {
      await _openPicker(t.brand, t.product, t.cropBytes);
      return;
    }
    if (t.status == TrackStatus.identifying) {
      _snack('Produk ini sedang dibaca — tunggu sebentar');
      return;
    }
    await _showUnreadableActions(t);
  }

  Future<void> _openPicker(String brand, String product, Uint8List? crop) => openProductPicker(
        context,
        brand: brand,
        product: product,
        source: 'live_scan',
        imageBytes: crop,
      );

  Future<void> _showUnreadableActions(ShelfTrack t) async {
    final canRetry = _pausedFrame != null || t.cropBytes != null;
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
            t.status == TrackStatus.unreadable
                ? 'Nama produk ini tidak dapat dibaca'
                : 'Produk ini belum dibaca',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text('Gambar mungkin kabur atau terlalu kecil.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
          const SizedBox(height: 8),
          ListTile(
            enabled: canRetry,
            leading: const Icon(Icons.refresh_rounded),
            title: const Text('Baca semula (gambar lebih tajam)'),
            onTap: () => Navigator.pop(ctx, 'retry'),
          ),
          ListTile(
            leading: const Icon(Icons.keyboard_rounded),
            title: const Text('Taip nama brand'),
            onTap: () => Navigator.pop(ctx, 'type'),
          ),
          ListTile(
            leading: const Icon(Icons.document_scanner_rounded),
            title: const Text('Imbas satu produk dari dekat (Scan Product)'),
            onTap: () => Navigator.pop(ctx, 'scan'),
          ),
        ]),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'retry':
        await _retryRead(t);
      case 'type':
        await _typeBrand(t);
      case 'scan':
        await Navigator.push(context, MaterialPageRoute(builder: (_) => const ScannerScreen()));
    }
  }

  Future<void> _retryRead(ShelfTrack t) async {
    _snack('Membaca semula…');
    _tracker.resetForRetry(t);
    _tracker.markIdentifying([t]);
    _refresh();
    try {
      Uint8List? crop;
      final frame = _pausedFrame;
      if (frame != null) {
        // Crop lebih besar dan tajam daripada tangkapan automatik
        final crops = await FrameCropper.crop(frame, (fw, fh) => _boxesForFrame([t.box], fw, fh), maxSide: 1280);
        if (crops.isNotEmpty && crops.first.isNotEmpty) crop = crops.first;
      }
      crop ??= t.cropBytes;
      if (crop == null) throw Exception('Tiada gambar — tekan "Sambung imbas" dan cuba lagi');
      await _identify([t], [crop]);
      if (t.status == TrackStatus.identifying) t.status = TrackStatus.unreadable;
    } catch (e) {
      t.status = TrackStatus.unreadable;
      _snack(e.toString().replaceFirst('Exception: ', ''));
    }
    _refresh();
    if (!mounted) return;
    if (t.status == TrackStatus.labelled) {
      await _openPicker(t.brand, t.product, t.cropBytes);
    } else {
      _snack('Masih tidak dapat dibaca. Taip nama brand, atau dekatkan kamera.');
    }
  }

  Future<void> _typeBrand(ShelfTrack t) async {
    final ctrl = TextEditingController();
    final brand = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nama brand pada pembungkusan'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'cth. Gardenia, Lipton, Milo'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Cari')),
        ],
      ),
    );
    final b = brand?.trim() ?? '';
    if (b.isEmpty || !mounted) return;
    await _openPicker(b, '', t.cropBytes);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(builder: (context, constraints) {
        _viewSize = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(children: [
          // Paparan kamera — dibina SEKALI sahaja
          Positioned.fill(child: _cameraView),
          // Lapisan atas — dilukis semula ~15 kali sesaat
          Positioned.fill(
            child: ValueListenableBuilder<int>(
              valueListenable: _repaint,
              builder: (context, _, __) => _overlay(context),
            ),
          ),
        ]);
      }),
    );
  }

  Widget _overlay(BuildContext context) {
    final tracks = _tracker.tracks;
    return Stack(children: [
      // Kotak — ketik mana-mana kotak
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: (d) => _onTapAt(d.localPosition),
          child: CustomPaint(
            painter: _BoxPainter([
              for (final t in tracks)
                (_toView(t.box), t.status, t.box.width * t.box.height < _tracker.minArea),
            ]),
          ),
        ),
      ),

      // Label (juga boleh ditekan)
      for (final t in tracks)
        if (t.status == TrackStatus.labelled) _labelChip(t),

      // Bar atas
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: Row(children: [
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close, color: Colors.white),
                style: IconButton.styleFrom(backgroundColor: Colors.black45),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
                  child: Text(
                    _statusText(tracks),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    maxLines: 3,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Panduan',
                onPressed: () => _showGuide(force: true),
                icon: const Icon(Icons.help_outline_rounded, color: Colors.white),
                style: IconButton.styleFrom(backgroundColor: Colors.black45),
              ),
            ]),
          ),
        ),
      ),

      // Bar bawah
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (_error != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: Colors.red.shade700.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(8)),
                  child: Text(_error!, style: const TextStyle(color: Colors.white, fontSize: 12)),
                ),
              FilledButton.icon(
                onPressed: _togglePause,
                icon: Icon(_paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                label: Text(_paused ? 'Sambung imbas' : 'Jeda untuk pilih produk'),
                style: FilledButton.styleFrom(
                  backgroundColor: _paused ? const Color(0xFF1B7A4B) : Colors.black87,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                ),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }

  String _statusText(List<ShelfTrack> tracks) {
    if (!_modelReady) return _error != null ? 'Model gagal dimuatkan' : 'Memuatkan model…';
    final labelled = tracks.where((t) => t.status == TrackStatus.labelled).length;
    final reading = tracks.where((t) => t.status == TrackStatus.identifying).length;
    final unreadable = tracks.where((t) => t.status == TrackStatus.unreadable).length;
    if (_paused) {
      return tracks.isEmpty
          ? 'Dijeda — tekan "Sambung imbas"'
          : 'Dijeda — tekan mana-mana kotak untuk semak status halal';
    }
    if (tracks.isEmpty) return 'Halakan kamera ke rak produk';
    if (tracks.length <= 2) {
      return 'Nampakkan 1–2 tingkat rak (jarak 30–50 cm) · untuk satu produk, guna Scan Product';
    }
    final parts = <String>['${tracks.length} produk'];
    if (labelled > 0) parts.add('$labelled dikenal pasti');
    if (reading > 0) parts.add('membaca $reading…');
    if (unreadable > 0) parts.add('$unreadable kabur — tekan kotak');
    if (!_tracker.isSteady && reading == 0) parts.add('pegang telefon diam');
    if (_perf.result == PerfTier.slow) parts.add('telefon perlahan');
    return parts.join(' · ');
  }

  Widget _labelChip(ShelfTrack t) {
    final r = _toView(t.box);
    final confirmed = t.suggested != null;
    const chipMaxWidth = 170.0;
    final double left = r.left.clamp(4.0, math.max(4.0, _viewSize.width - chipMaxWidth - 4)).toDouble();
    final double top = (r.top - 30).clamp(4.0, math.max(4.0, _viewSize.height - 34)).toDouble();
    return Positioned(
      left: left,
      top: top,
      child: GestureDetector(
        onTap: () async {
          if (!_paused) await _togglePause();
          if (mounted) await _openPicker(t.brand, t.product, t.cropBytes);
        },
        child: Container(
          constraints: const BoxConstraints(maxWidth: chipMaxWidth),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: confirmed ? const Color(0xFF1B7A4B) : const Color(0xFF1565C0),
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 4)],
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (confirmed) const Icon(Icons.groups_rounded, color: Colors.white, size: 14),
            if (confirmed) const SizedBox(width: 4),
            Flexible(
              child: Text(
                t.label,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Lukis kotak setiap track. Warna ikut status:
///   putih = baru dikesan, kuning = sedang dibaca, biru = dikenal pasti,
///   kelabu + "?" = tidak dapat dibaca (tekan untuk pilihan),
///   putih nipis = terlalu kecil untuk dibaca (dekatkan kamera)
class _BoxPainter extends CustomPainter {
  final List<(Rect, TrackStatus, bool)> boxes;
  _BoxPainter(this.boxes);

  @override
  void paint(Canvas canvas, Size size) {
    for (final (rect, status, tooSmall) in boxes) {
      final color = switch (status) {
        TrackStatus.pending => tooSmall ? Colors.white38 : Colors.white,
        TrackStatus.identifying => Colors.amberAccent,
        TrackStatus.labelled => const Color(0xFF42A5F5),
        TrackStatus.unreadable => Colors.grey.shade400,
      };
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = switch (status) {
          TrackStatus.labelled || TrackStatus.identifying => 2.5,
          _ => tooSmall ? 1.0 : 1.8,
        }
        ..color = color;
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(4)), paint);
      if (status == TrackStatus.unreadable && rect.width > 24 && rect.height > 24) {
        final tp = TextPainter(
          text: TextSpan(
            text: '?',
            style: TextStyle(color: Colors.grey.shade300, fontSize: 18, fontWeight: FontWeight.bold),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, rect.center - Offset(tp.width / 2, tp.height / 2));
      }
    }
  }

  @override
  bool shouldRepaint(_BoxPainter old) => true;
}
