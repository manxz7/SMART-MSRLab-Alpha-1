// ============================================================
// shelf_tracker.dart — Jejak produk dari frame ke frame (Live Scan Rak)
// ============================================================
// YOLO memberi senarai kotak baharu pada SETIAP frame, tanpa tahu kotak mana
// adalah produk yang sama dengan frame sebelumnya. Tracker ini:
//
//   1. Padankan kotak baharu dengan track sedia ada (IoU — kadar pertindihan kotak)
//   2. Beri setiap produk ID tetap supaya label tidak "melompat"
//   3. Tentukan bila produk sudah STABIL (dilihat cukup lama) → sedia untuk dibaca
//   4. Buang track yang hilang dari kamera lebih dari [lostAfter]
//
// Semua koordinat ternormal (0–1) relatif kepada gambar kamera.
// Kod ini Dart tulen (tiada Flutter) supaya mudah diuji: test/shelf_tracker_test.dart
// ============================================================

import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'product_match_service.dart';

enum TrackStatus {
  /// Baru dikesan — belum cukup stabil / belum dihantar
  pending,

  /// Crop sedang dibaca oleh server
  identifying,

  /// Nama sudah diperoleh
  labelled,

  /// Server tidak dapat membaca brand (crop kabur/kecil)
  unreadable,
}

class ShelfTrack {
  final int id;
  Rect box;
  final DateTime firstSeen;
  DateTime lastSeen;
  int hits = 1;
  TrackStatus status = TrackStatus.pending;
  int attempts = 0;
  DateTime? retryAfter;

  String brand = '';
  String product = '';
  String label = '';
  ProductCandidate? suggested;

  /// Crop yang dihantar ke server — dihantar semula bersama maklum balas pengguna.
  Uint8List? cropBytes;

  ShelfTrack(this.id, this.box, DateTime now)
      : firstSeen = now,
        lastSeen = now;

  Duration age(DateTime now) => now.difference(firstSeen);
}

class ShelfTracker {
  /// IoU minimum untuk dianggap produk yang sama
  final double matchIou;

  /// Buang track yang tidak dilihat selama ini
  final Duration lostAfter;

  /// Produk mesti dilihat sekurang-kurangnya selama ini sebelum dibaca
  final Duration stableAfter;

  /// ...dan dalam sekurang-kurangnya sekian banyak frame
  final int minHits;

  /// Kotak terlalu kecil (luas relatif) tidak boleh dibaca — abaikan
  final double minArea;

  /// Had percubaan baca semula untuk satu produk
  final int maxAttempts;

  final Map<int, ShelfTrack> _tracks = {};
  int _nextId = 1;

  /// Anggaran pergerakan kamera: purata anjakan pusat kotak (ternormal) antara
  /// frame, dilicinkan. Kecil = telefon dipegang diam.
  double motion = 1.0;

  /// Telefon cukup diam untuk menangkap gambar yang tajam.
  bool get isSteady => motion < steadyMotion;

  /// Had pergerakan untuk dianggap diam (≈1% lebar skrin setiap frame)
  final double steadyMotion;

  ShelfTracker({
    this.matchIou = 0.3,
    this.lostAfter = const Duration(milliseconds: 1500),
    this.stableAfter = const Duration(milliseconds: 400),
    this.minHits = 3,
    this.minArea = 0.004,
    this.maxAttempts = 2,
    this.steadyMotion = 0.012,
  });

  List<ShelfTrack> get tracks => _tracks.values.toList(growable: false);

  void clear() {
    _tracks.clear();
    motion = 1.0;
  }

  static double iou(Rect a, Rect b) {
    final inter = a.intersect(b);
    if (inter.width <= 0 || inter.height <= 0) return 0;
    final i = inter.width * inter.height;
    final u = a.width * a.height + b.width * b.height - i;
    return u <= 0 ? 0 : i / u;
  }

  /// Kemas kini dengan kotak dari satu frame YOLO.
  void update(List<Rect> detections, DateTime now) {
    final unmatched = _tracks.values.toSet();
    final dets = detections.where((d) => d.width > 0 && d.height > 0).toList()
      ..sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));

    var moveSum = 0.0;
    var moveCount = 0;
    for (final d in dets) {
      ShelfTrack? best;
      var bestIou = matchIou;
      for (final t in unmatched) {
        final v = iou(t.box, d);
        if (v >= bestIou) {
          bestIou = v;
          best = t;
        }
      }
      if (best != null) {
        unmatched.remove(best);
        moveSum += (best.box.center - d.center).distance;
        moveCount++;
        // Purata bergerak supaya kotak tidak bergegar
        best.box = Rect.lerp(best.box, d, 0.6)!;
        best.lastSeen = now;
        best.hits++;
      } else {
        final t = ShelfTrack(_nextId++, d, now);
        _tracks[t.id] = t;
      }
    }

    // Tiada kotak yang sepadan dengan frame sebelum → kamera bergerak jauh
    final frameMotion = moveCount == 0 ? 1.0 : moveSum / moveCount;
    motion = motion * 0.5 + frameMotion * 0.5;

    _tracks.removeWhere((_, t) => now.difference(t.lastSeen) > lostAfter);
  }

  /// Track paling kecil yang mengandungi titik [p] (ternormal) — untuk ketikan.
  ShelfTrack? trackAt(Offset p) {
    ShelfTrack? best;
    for (final t in _tracks.values) {
      if (!t.box.contains(p)) continue;
      if (best == null || t.box.width * t.box.height < best.box.width * best.box.height) best = t;
    }
    return best;
  }

  /// Benarkan track dibaca semula (cth. pengguna tekan "Baca semula").
  void resetForRetry(ShelfTrack t) {
    t.status = TrackStatus.pending;
    t.attempts = 0;
    t.retryAfter = null;
  }

  /// Track yang stabil dan belum dibaca, terbesar dahulu (paling mudah dibaca).
  List<ShelfTrack> readyToIdentify(DateTime now, {int max = 12}) {
    final ready = _tracks.values.where((t) {
      if (t.status != TrackStatus.pending) return false;
      if (t.attempts >= maxAttempts) return false;
      if (t.retryAfter != null && now.isBefore(t.retryAfter!)) return false;
      if (now.difference(t.lastSeen) > const Duration(milliseconds: 300)) return false;
      if (t.age(now) < stableAfter || t.hits < minHits) return false;
      return t.box.width * t.box.height >= minArea;
    }).toList()
      ..sort((a, b) => (b.box.width * b.box.height).compareTo(a.box.width * a.box.height));
    return ready.take(max).toList();
  }

  /// Tandakan track sedang dibaca.
  void markIdentifying(Iterable<ShelfTrack> ts) {
    for (final t in ts) {
      t.status = TrackStatus.identifying;
      t.attempts++;
    }
  }

  /// Simpan hasil /identify-shelf. Track yang sudah hilang diabaikan.
  void applyResult(ShelfTrack t, ShelfItem item, Uint8List? crop) {
    if (!_tracks.containsKey(t.id)) return;
    t.cropBytes = crop;
    if (item.readable) {
      t.status = TrackStatus.labelled;
      t.brand = item.brand;
      t.product = item.product;
      t.label = item.label;
      t.suggested = item.suggested;
    } else {
      t.status = TrackStatus.unreadable;
    }
  }

  /// Gagal (rangkaian/server) → cuba semula kemudian.
  void markFailed(Iterable<ShelfTrack> ts, DateTime now) {
    for (final t in ts) {
      if (!_tracks.containsKey(t.id)) continue;
      t.status = TrackStatus.pending;
      t.retryAfter = now.add(const Duration(seconds: 3));
    }
  }
}
