// Ujian FrameCropper — pastikan crop mengambil KAWASAN YANG BETUL.
// (Regresi sebelum ini: crop dari kawasan salah → Qwen jawab UNKNOWN → semua kotak "?")
// Jalankan: flutter test test/frame_cropper_test.dart

import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:smart_sandbox/services/frame_cropper.dart';

/// Gambar 400×600 (potret, seperti foto telefon) dengan 4 sukuan berwarna:
///   kiri-atas merah, kanan-atas hijau, kiri-bawah biru, kanan-bawah kuning
Uint8List _quadrantJpeg() {
  final im = img.Image(width: 400, height: 600);
  img.fillRect(im, x1: 0, y1: 0, x2: 199, y2: 299, color: img.ColorRgb8(255, 0, 0));
  img.fillRect(im, x1: 200, y1: 0, x2: 399, y2: 299, color: img.ColorRgb8(0, 255, 0));
  img.fillRect(im, x1: 0, y1: 300, x2: 199, y2: 599, color: img.ColorRgb8(0, 0, 255));
  img.fillRect(im, x1: 200, y1: 300, x2: 399, y2: 599, color: img.ColorRgb8(255, 255, 0));
  return img.encodeJpg(im, quality: 95);
}

img.Pixel _centre(Uint8List jpeg) {
  final d = img.decodeJpg(jpeg)!;
  return d.getPixel(d.width ~/ 2, d.height ~/ 2);
}

void main() {
  testWidgets('crop mengambil sukuan yang betul dan saiz frame yang betul', (tester) async {
    await tester.runAsync(() async {
      Size? seen;
      final crops = await FrameCropper.crop(_quadrantJpeg(), (w, h) {
        seen = Size(w, h);
        return const [
          Rect.fromLTWH(0.1, 0.1, 0.3, 0.3), // dalam merah
          Rect.fromLTWH(0.6, 0.6, 0.3, 0.3), // dalam kuning
          Rect.fromLTWH(0.6, 0.1, 0.3, 0.3), // dalam hijau
        ];
      });

      expect(seen, const Size(400, 600), reason: 'frame mesti dinyahkod dengan orientasi asal');
      expect(crops.length, 3);

      final red = _centre(crops[0]);
      expect(red.r, greaterThan(200));
      expect(red.g, lessThan(60));

      final yellow = _centre(crops[1]);
      expect(yellow.r, greaterThan(200));
      expect(yellow.g, greaterThan(200));
      expect(yellow.b, lessThan(60));

      final green = _centre(crops[2]);
      expect(green.g, greaterThan(200));
      expect(green.r, lessThan(60));
    });
  });

  testWidgets('crop besar dikecilkan ke maxSide, kotak terlalu kecil → kosong', (tester) async {
    await tester.runAsync(() async {
      final crops = await FrameCropper.crop(
        _quadrantJpeg(),
        (w, h) => const [Rect.fromLTWH(0, 0, 1, 1), Rect.fromLTWH(0.5, 0.5, 0.001, 0.001)],
        maxSide: 300,
      );
      final big = img.decodeJpg(crops[0])!;
      expect(big.height, 300);
      expect(big.width, 200);
      expect(crops[1], isEmpty);
    });
  });
}
