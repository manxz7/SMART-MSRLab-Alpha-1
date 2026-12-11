// ============================================================
// live_scan_guide.dart — Panduan pengguna + semakan prestasi telefon (Live Scan Rak)
// ============================================================
// 1. showLiveScanGuide(): panduan ringkas sebelum mula mengimbas (boleh dipilih
//    "Jangan tunjuk lagi"; boleh dibuka semula dari butang "?" di skrin Live Scan).
// 2. DevicePerformance: kelaskan telefon (laju / sederhana / perlahan) dari masa
//    sebenar model YOLO memproses setiap frame di telefon itu sendiri — lebih
//    tepat daripada meneka dari nama cip.
// ============================================================

import 'package:flutter/material.dart';

import '../main.dart' show gPrefs;

const _kGuideSeen = 'live_scan_guide_seen';
const _kPerfTier = 'live_scan_perf_tier';
const _kPerfMs = 'live_scan_perf_ms';
const _kSlowWarned = 'live_scan_slow_warned';

/// Apa yang pengguna pilih di skrin panduan.
enum GuideChoice { start, useScanProduct }

/// Papar panduan jika belum pernah ditutup dengan "Jangan tunjuk lagi"
/// (atau sentiasa jika [force]). Pulangkan null jika tidak dipaparkan.
Future<GuideChoice?> showLiveScanGuide(BuildContext context, {bool force = false}) async {
  if (!force && (gPrefs.getBool(_kGuideSeen) ?? false)) return null;
  return showModalBottomSheet<GuideChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: force,
    enableDrag: force,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => const _GuideSheet(),
  );
}

class _GuideSheet extends StatefulWidget {
  const _GuideSheet();

  @override
  State<_GuideSheet> createState() => _GuideSheetState();
}

class _GuideSheetState extends State<_GuideSheet> {
  bool _dontShow = gPrefs.getBool(_kGuideSeen) ?? false;

  void _close(GuideChoice choice) {
    gPrefs.setBool(_kGuideSeen, _dontShow);
    Navigator.pop(context, choice);
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final tier = DevicePerformance.savedTier;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Cara guna Live Scan Rak',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text('Ikut langkah ini supaya nama produk dikesan dengan cepat dan tepat.',
            style: TextStyle(color: Colors.grey.shade600)),
        const SizedBox(height: 16),
        const _Step(
          icon: Icons.straighten_rounded,
          title: 'Jarak 30–50 cm dari rak',
          body: 'Cukup dekat supaya NAMA BRAND pada bungkusan jelas dibaca. '
              'Nampak 1–2 tingkat rak sahaja, bukan seluruh lorong.',
        ),
        const _Step(
          icon: Icons.pan_tool_alt_rounded,
          title: 'Pegang telefon diam 2–3 saat',
          body: 'Kotak putih → kuning (sedang dibaca) → biru dengan nama produk. '
              'Jangan gerakkan telefon sehingga nama keluar.',
        ),
        const _Step(
          icon: Icons.wb_sunny_rounded,
          title: 'Cahaya cukup, elak silau',
          body: 'Pantulan lampu pada plastik bungkusan menyukarkan bacaan. '
              'Condongkan sedikit telefon jika ada silau.',
        ),
        const _Step(
          icon: Icons.touch_app_rounded,
          title: 'Tekan "Jeda", kemudian tekan nama produk',
          body: 'Pilih produk yang betul dari senarai JAKIM untuk melihat status halal. '
              'Kotak "?" pun boleh ditekan untuk baca semula.',
        ),
        const _Step(
          icon: Icons.document_scanner_rounded,
          title: 'Satu produk sahaja? Guna Scan Product',
          body: 'Scan Product lebih tepat untuk satu produk dari dekat, '
              'dan lebih sesuai untuk telefon yang perlahan.',
        ),
        if (tier == PerfTier.slow) ...[
          const SizedBox(height: 4),
          _perfNotice(context),
        ],
        const SizedBox(height: 8),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _dontShow,
          onChanged: (v) => setState(() => _dontShow = v ?? false),
          title: const Text('Jangan tunjuk panduan ini lagi'),
        ),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => _close(GuideChoice.useScanProduct),
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              child: const Text('Guna Scan Product'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              onPressed: () => _close(GuideChoice.start),
              style: FilledButton.styleFrom(
                backgroundColor: primary,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Mula imbas'),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _perfNotice(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.orange.shade200),
        ),
        child: Row(children: [
          Icon(Icons.speed_rounded, color: Colors.orange.shade800),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Telefon ini dikesan agak perlahan untuk Live Scan. '
              'Scan Product disyorkan untuk pengalaman yang lebih lancar.',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ]),
      );
}

class _Step extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  const _Step({required this.icon, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(
          radius: 20,
          backgroundColor: primary.withValues(alpha: 0.1),
          child: Icon(icon, color: primary, size: 22),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            const SizedBox(height: 2),
            Text(body, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
          ]),
        ),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Semakan prestasi telefon
// ─────────────────────────────────────────────────────────────────────────────

enum PerfTier { fast, medium, slow }

/// Kelaskan telefon dari masa inferens YOLO (ms setiap frame), diukur di telefon
/// itu sendiri semasa Live Scan. Ambang untuk model YOLO11n 640 px:
///   laju      ≤ 50 ms   (flagship — GPU/NPU)
///   sederhana ≤ 120 ms  (midrange)
///   perlahan  > 120 ms  (entry-level / CPU sahaja)
class DevicePerformance {
  static const fastMaxMs = 50.0;
  static const mediumMaxMs = 120.0;

  /// Abaikan frame awal (model "memanaskan" diri) dan kumpul sekian banyak sampel.
  static const _warmupFrames = 10;
  static const _samplesNeeded = 30;

  final List<double> _samples = [];
  int _seen = 0;
  PerfTier? result;
  double? medianMs;

  static PerfTier classify(double inferenceMs) {
    if (inferenceMs <= fastMaxMs) return PerfTier.fast;
    if (inferenceMs <= mediumMaxMs) return PerfTier.medium;
    return PerfTier.slow;
  }

  /// Tambah satu sampel. Pulangkan keputusan SEKALI sahaja, bila cukup sampel.
  PerfTier? add(double inferenceMs) {
    if (result != null || inferenceMs <= 0) return null;
    if (++_seen <= _warmupFrames) return null;
    _samples.add(inferenceMs);
    if (_samples.length < _samplesNeeded) return null;
    final sorted = [..._samples]..sort();
    medianMs = sorted[sorted.length ~/ 2];
    result = classify(medianMs!);
    gPrefs.setString(_kPerfTier, result!.name);
    gPrefs.setDouble(_kPerfMs, medianMs!);
    return result;
  }

  /// Keputusan terakhir yang disimpan (null jika belum pernah diukur).
  static PerfTier? get savedTier {
    final name = gPrefs.getString(_kPerfTier);
    for (final t in PerfTier.values) {
      if (t.name == name) return t;
    }
    return null;
  }

  static double? get savedMs => gPrefs.getDouble(_kPerfMs);

  /// Amaran "telefon perlahan" hanya ditunjuk sekali (kecuali pengguna mahu lagi).
  static bool get slowWarned => gPrefs.getBool(_kSlowWarned) ?? false;
  static set slowWarned(bool v) => gPrefs.setBool(_kSlowWarned, v);

  static String label(PerfTier t) => switch (t) {
        PerfTier.fast => 'Laju',
        PerfTier.medium => 'Sederhana',
        PerfTier.slow => 'Perlahan',
      };
}
