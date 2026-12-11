// Ujian untuk ShelfTracker (Live Scan Rak)
// Jalankan: flutter test test/shelf_tracker_test.dart

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_sandbox/services/product_match_service.dart';
import 'package:smart_sandbox/services/shelf_tracker.dart';

void main() {
  final t0 = DateTime(2026, 1, 1, 12);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));
  const a = Rect.fromLTWH(0.10, 0.10, 0.20, 0.30);
  const b = Rect.fromLTWH(0.50, 0.10, 0.20, 0.30);

  test('kotak yang bergerak sedikit kekal ID yang sama', () {
    final tr = ShelfTracker();
    tr.update([a, b], at(0));
    final ids = tr.tracks.map((t) => t.id).toSet();
    tr.update([a.shift(const Offset(0.01, 0.01)), b.shift(const Offset(-0.01, 0))], at(33));
    expect(tr.tracks.length, 2);
    expect(tr.tracks.map((t) => t.id).toSet(), ids);
  });

  test('produk hanya sedia dibaca selepas stabil', () {
    final tr = ShelfTracker();
    for (var ms = 0; ms <= 300; ms += 33) {
      tr.update([a], at(ms));
    }
    expect(tr.readyToIdentify(at(300)), isEmpty, reason: 'belum cukup lama');
    for (var ms = 333; ms <= 700; ms += 33) {
      tr.update([a], at(ms));
    }
    expect(tr.readyToIdentify(at(700)).length, 1);
  });

  test('kotak terlalu kecil tidak dihantar', () {
    final tr = ShelfTracker();
    const tiny = Rect.fromLTWH(0.5, 0.5, 0.03, 0.03);
    for (var ms = 0; ms <= 800; ms += 33) {
      tr.update([tiny], at(ms));
    }
    expect(tr.readyToIdentify(at(800)), isEmpty);
  });

  test('track hilang dibuang selepas lostAfter', () {
    final tr = ShelfTracker();
    tr.update([a], at(0));
    tr.update([], at(1000));
    expect(tr.tracks.length, 1);
    tr.update([], at(1600));
    expect(tr.tracks, isEmpty);
  });

  test('hasil server: label dan tidak dihantar semula', () {
    final tr = ShelfTracker();
    for (var ms = 0; ms <= 700; ms += 33) {
      tr.update([a], at(ms));
    }
    final ready = tr.readyToIdentify(at(700));
    tr.markIdentifying(ready);
    expect(tr.readyToIdentify(at(700)), isEmpty, reason: 'sedang dibaca');
    tr.applyResult(
      ready.first,
      ShelfItem(index: 0, readable: true, brand: 'Lipton', product: 'Ekstra Kaw', label: 'Lipton Ekstra Kaw'),
      null,
    );
    expect(tr.tracks.first.status, TrackStatus.labelled);
    expect(tr.tracks.first.label, 'Lipton Ekstra Kaw');
    expect(tr.readyToIdentify(at(800)), isEmpty);
  });

  test('gagal rangkaian → cuba semula selepas 3 saat, maksimum 2 kali', () {
    final tr = ShelfTracker();
    for (var ms = 0; ms <= 700; ms += 33) {
      tr.update([a], at(ms));
    }
    var ready = tr.readyToIdentify(at(700));
    tr.markIdentifying(ready);
    tr.markFailed(ready, at(700));
    for (var ms = 733; ms <= 3800; ms += 33) {
      tr.update([a], at(ms));
    }
    expect(tr.readyToIdentify(at(2000)), isEmpty, reason: 'masih dalam tempoh tunggu');
    ready = tr.readyToIdentify(at(3800));
    expect(ready.length, 1);
    tr.markIdentifying(ready);
    tr.markFailed(ready, at(3800));
    for (var ms = 3833; ms <= 7000; ms += 33) {
      tr.update([a], at(ms));
    }
    expect(tr.readyToIdentify(at(7000)), isEmpty, reason: 'had 2 percubaan');
  });

  test('telefon diam vs bergerak', () {
    final tr = ShelfTracker();
    for (var ms = 0; ms <= 500; ms += 66) {
      tr.update([a, b], at(ms));
    }
    expect(tr.isSteady, isTrue, reason: 'kotak tidak bergerak');
    for (var i = 1; i <= 6; i++) {
      final dx = 0.04 * i;
      tr.update([a.shift(Offset(dx, 0)), b.shift(Offset(dx, 0))], at(500 + i * 66));
    }
    expect(tr.isSteady, isFalse, reason: 'kamera digerakkan');
  });

  test('ketik memilih kotak terkecil yang mengandungi titik', () {
    final tr = ShelfTracker();
    const big = Rect.fromLTWH(0.0, 0.0, 0.8, 0.8);
    const small = Rect.fromLTWH(0.1, 0.1, 0.1, 0.1);
    tr.update([big, small], at(0));
    expect(tr.trackAt(const Offset(0.15, 0.15))!.box, small);
    expect(tr.trackAt(const Offset(0.6, 0.6))!.box, big);
    expect(tr.trackAt(const Offset(0.95, 0.95)), isNull);
  });

  test('baca semula: track tidak dapat dibaca boleh dihantar lagi', () {
    final tr = ShelfTracker();
    for (var ms = 0; ms <= 700; ms += 33) {
      tr.update([a], at(ms));
    }
    final t = tr.readyToIdentify(at(700)).first;
    tr.markIdentifying([t]);
    tr.applyResult(t, ShelfItem(index: 0, readable: false, brand: '', product: '', label: ''), null);
    expect(t.status, TrackStatus.unreadable);
    tr.resetForRetry(t);
    expect(t.status, TrackStatus.pending);
    expect(t.attempts, 0);
  });
}
