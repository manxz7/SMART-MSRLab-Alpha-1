// ============================================================
// frame_cropper.dart — Potong produk dari frame kamera (Live Scan Rak)
// ============================================================
// Untuk mengelak skrin tersekat (lag) semasa kamera bergerak:
//   1. Nyahkod JPEG dibuat oleh enjin Flutter (bukan thread paparan) pada saiz
//      penuh supaya putaran EXIF foto kamera dipatuhi.
//   2. Crop + encode JPEG dibuat dalam ISOLATE (thread berasingan) guna
//      package:image, jadi thread paparan bebas melukis kamera.
//
// Kotak ternormal (0–1) ditambah sedikit ruang supaya teks di tepi pembungkusan
// tidak terpotong.
// ============================================================

import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

class FrameCropper {
  /// Sisi terpanjang setiap crop yang dihantar ke server.
  static const int cropMaxSide = 512;

  /// Ruang tambahan di sekeliling kotak (peratus saiz kotak).
  static const double padding = 0.12;

  /// Potong kotak daripada [frameBytes] (JPEG/PNG). [boxesFor] menerima saiz
  /// frame sebenar dan memulangkan kotak ternormal (0–1) relatif kepada frame
  /// itu. Pulangkan JPEG untuk setiap kotak (kosong jika kotak tidak sah),
  /// ikut urutan yang sama.
  static Future<List<Uint8List>> crop(
    Uint8List frameBytes,
    List<ui.Rect> Function(double frameWidth, double frameHeight) boxesFor, {
    int maxSide = cropMaxSide,
  }) async {
    // ── Nyahkod (enjin Flutter, bukan thread paparan) pada saiz PENUH ──────
    // JANGAN guna ImageDescriptor + targetWidth/targetHeight: saiz yang
    // dilaporkannya tidak mengambil kira putaran EXIF foto kamera, jadi gambar
    // menjadi herot/terputar dan setiap crop mengambil kawasan yang salah
    // (punca hampir semua kotak jadi "?" dalam versi sebelum ini).
    // instantiateImageCodec tanpa saiz sasaran mematuhi putaran EXIF.
    final codec = await ui.instantiateImageCodec(frameBytes);
    final frame = (await codec.getNextFrame()).image;
    final w = frame.width;
    final h = frame.height;
    final rgba = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
    frame.dispose();
    codec.dispose();
    if (rgba == null) return [];

    // Kotak → piksel (dengan ruang tepi), dihantar sebagai senarai nombor
    final rects = <List<int>>[];
    for (final b in boxesFor(w.toDouble(), h.toDouble())) {
      final padX = b.width * padding;
      final padY = b.height * padding;
      final l = ((b.left - padX).clamp(0.0, 1.0) * w).round();
      final t = ((b.top - padY).clamp(0.0, 1.0) * h).round();
      final r = ((b.right + padX).clamp(0.0, 1.0) * w).round();
      final btm = ((b.bottom + padY).clamp(0.0, 1.0) * h).round();
      rects.add([l, t, r - l, btm - t]);
    }

    // ── Crop + JPEG dalam isolate ─────────────────────────────────────────
    final pixels = TransferableTypedData.fromList([rgba.buffer.asUint8List()]);
    return Isolate.run(() => _cropAll(pixels, w, h, rects, maxSide));
  }

  static List<Uint8List> _cropAll(
    TransferableTypedData pixels,
    int w,
    int h,
    List<List<int>> rects,
    int maxSide,
  ) {
    final source = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: pixels.materialize(),
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final out = <Uint8List>[];
    for (final r in rects) {
      if (r[2] < 8 || r[3] < 8) {
        out.add(Uint8List(0));
        continue;
      }
      var c = img.copyCrop(source, x: r[0], y: r[1], width: r[2], height: r[3]);
      final longest = math.max(c.width, c.height);
      if (longest > maxSide) {
        c = c.width >= c.height
            ? img.copyResize(c, width: maxSide, interpolation: img.Interpolation.average)
            : img.copyResize(c, height: maxSide, interpolation: img.Interpolation.average);
      }
      out.add(img.encodeJpg(c, quality: 82));
    }
    return out;
  }
}
