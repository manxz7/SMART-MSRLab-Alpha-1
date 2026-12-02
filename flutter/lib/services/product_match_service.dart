// ============================================================
// product_match_service.dart — MODULE DIKONGSI: kenal pasti produk + belajar
// ============================================================
// Digunakan oleh:
//   • Scan Product (scanner_screen.dart)
//   • Live Scan Rak (akan datang)
//
// Endpoint server (backend/api.py):
//   GET  /candidates      → senarai produk JAKIM yang brand-nya sepadan
//   POST /scan-feedback   → simpan pilihan pengguna ("train")
//   POST /identify-shelf  → baca nama sehingga 12 crop sekaligus
// ============================================================

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../main.dart' show apiBaseUrl, gPrefs, HalalProduct;

/// Satu calon dalam senarai "Produk mana yang anda lihat?"
class ProductCandidate {
  final HalalProduct product;

  /// Berapa kali pengguna lain memilih produk ini untuk bacaan yang sama.
  final int votes;

  /// Bagaimana brand dipadankan:
  ///   brand_exact  — brand sama tepat (paling dipercayai)
  ///   brand_word   — brand muncul sebagai perkataan dalam nama brand JAKIM
  ///   brand_fuzzy  — ejaan hampir sama (AI mungkin salah baca huruf)
  ///   product_name — brand hanya muncul dalam nama produk (perlu berhati-hati)
  final String matchType;

  ProductCandidate({required this.product, required this.votes, required this.matchType});

  bool get needsCaution => matchType == 'brand_fuzzy' || matchType == 'product_name';

  factory ProductCandidate.fromJson(Map<String, dynamic> json) => ProductCandidate(
        product: HalalProduct.fromJson(json),
        votes: (json['votes'] as num?)?.toInt() ?? 0,
        matchType: (json['match_type'] as String?) ?? 'brand_exact',
      );
}

/// Hasil /candidates
class CandidateResult {
  final bool brandFound;
  final List<ProductCandidate> candidates;
  CandidateResult({required this.brandFound, required this.candidates});
}

/// Satu item hasil /identify-shelf (untuk Live Scan Rak)
class ShelfItem {
  final int index;
  final bool readable;
  final String brand;
  final String product;
  final String label;
  final ProductCandidate? suggested;

  ShelfItem({
    required this.index,
    required this.readable,
    required this.brand,
    required this.product,
    required this.label,
    this.suggested,
  });

  factory ShelfItem.fromJson(Map<String, dynamic> json) => ShelfItem(
        index: (json['index'] as num?)?.toInt() ?? 0,
        readable: json['readable'] == true,
        brand: (json['brand'] as String?) ?? '',
        product: (json['product'] as String?) ?? '',
        label: (json['label'] as String?) ?? '',
        suggested: json['suggested'] is Map<String, dynamic>
            ? ProductCandidate.fromJson(json['suggested'] as Map<String, dynamic>)
            : null,
      );
}

/// Hasil /scan-feedback
class FeedbackResult {
  final int votes;
  final bool confirmed;
  FeedbackResult({required this.votes, required this.confirmed});
}

class ProductMatchService {
  static const _timeout = Duration(seconds: 60);
  static const _kDeviceId = 'device_id';

  /// ID rawak untuk peranti ini (bukan maklumat peribadi) — supaya satu
  /// peranti yang menghantar pilihan berulang kali boleh dikenal pasti nanti.
  static String get deviceId {
    var id = gPrefs.getString(_kDeviceId);
    if (id == null || id.isEmpty) {
      final r = Random.secure();
      id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      gPrefs.setString(_kDeviceId, id);
    }
    return id;
  }

  /// GET /candidates — senarai produk JAKIM untuk brand yang dibaca AI.
  static Future<CandidateResult> fetchCandidates(String brand, String product, {int limit = 15}) async {
    final uri = Uri.parse('$apiBaseUrl/candidates').replace(queryParameters: {
      'brand': brand,
      'product': product,
      'limit': '$limit',
    });
    final res = await http.get(uri).timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('Gagal dapatkan senarai produk (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final list = (data['candidates'] as List? ?? [])
        .map((e) => ProductCandidate.fromJson(e as Map<String, dynamic>))
        .toList();
    return CandidateResult(brandFound: data['brand_found'] == true, candidates: list);
  }

  /// POST /scan-feedback — simpan pilihan pengguna.
  /// Hantar [chosenProductId], ATAU [notInList] = true jika tiada yang sepadan.
  static Future<FeedbackResult> sendFeedback({
    required String readBrand,
    required String readProduct,
    int? chosenProductId,
    bool notInList = false,
    required String source, // 'scan_product' | 'live_scan'
    Uint8List? imageBytes,
  }) async {
    final req = http.MultipartRequest('POST', Uri.parse('$apiBaseUrl/scan-feedback'))
      ..fields['read_brand'] = readBrand
      ..fields['read_product'] = readProduct
      ..fields['not_in_list'] = notInList ? 'true' : 'false'
      ..fields['source'] = source
      ..fields['device_id'] = deviceId;
    if (chosenProductId != null && !notInList) {
      req.fields['chosen_product_id'] = '$chosenProductId';
    }
    if (imageBytes != null) {
      req.files.add(http.MultipartFile.fromBytes('file', imageBytes, filename: 'crop.jpg'));
    }
    final res = await http.Response.fromStream(await req.send().timeout(_timeout));
    if (res.statusCode != 200) {
      throw Exception('Gagal simpan pilihan (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return FeedbackResult(
      votes: (data['votes'] as num?)?.toInt() ?? 0,
      confirmed: data['confirmed'] == true,
    );
  }

  /// POST /identify-shelf — baca nama sehingga 12 crop sekaligus (Live Scan Rak).
  static Future<List<ShelfItem>> identifyShelf(List<Uint8List> crops) async {
    if (crops.isEmpty) return [];
    final req = http.MultipartRequest('POST', Uri.parse('$apiBaseUrl/identify-shelf'));
    for (var i = 0; i < crops.length && i < 12; i++) {
      req.files.add(http.MultipartFile.fromBytes('files', crops[i], filename: 'crop$i.jpg'));
    }
    final res = await http.Response.fromStream(await req.send().timeout(_timeout));
    if (res.statusCode != 200) {
      throw Exception('Gagal kenal pasti produk (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['items'] as List? ?? [])
        .map((e) => ShelfItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}
