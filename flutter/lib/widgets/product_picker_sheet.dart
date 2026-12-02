// ============================================================
// product_picker_sheet.dart — MODULE DIKONGSI: "Produk mana yang anda lihat?"
// ============================================================
// Aliran:
//   1. AI baca nama (cth. "Lipton Ekstra Kaw")
//   2. Pengguna buka sheet ini → senarai produk JAKIM dari brand yang sepadan
//   3. Pengguna pilih → pilihan dihantar ke server (/scan-feedback) → app "belajar"
//   4. Halaman status halal untuk produk yang dipilih
//
// Prinsip: app TIDAK melabel HALAL berdasarkan tekaan AI. Pengguna yang mengesahkan.
//
// Guna:
//   await openProductPicker(context, brand: 'Lipton', product: 'Ekstra Kaw',
//       source: 'scan_product', imageBytes: bytes);
// ============================================================

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../main.dart' show HalalProduct;
import '../services/product_match_service.dart';

/// Buka sheet pemilihan produk. [initialCandidates] boleh diberi jika sudah ada
/// (cth. dari /scan-image) supaya tak perlu panggil server sekali lagi.
Future<void> openProductPicker(
  BuildContext context, {
  required String brand,
  required String product,
  required String source,
  Uint8List? imageBytes,
  List<ProductCandidate>? initialCandidates,
  bool? brandFound,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _ProductPickerSheet(
      brand: brand,
      product: product,
      source: source,
      imageBytes: imageBytes,
      initialCandidates: initialCandidates,
      brandFound: brandFound,
      parentContext: context,
    ),
  );
}

class _ProductPickerSheet extends StatefulWidget {
  final String brand;
  final String product;
  final String source;
  final Uint8List? imageBytes;
  final List<ProductCandidate>? initialCandidates;
  final bool? brandFound;
  final BuildContext parentContext;

  const _ProductPickerSheet({
    required this.brand,
    required this.product,
    required this.source,
    required this.imageBytes,
    required this.initialCandidates,
    required this.brandFound,
    required this.parentContext,
  });

  @override
  State<_ProductPickerSheet> createState() => _ProductPickerSheetState();
}

class _ProductPickerSheetState extends State<_ProductPickerSheet> {
  List<ProductCandidate> _candidates = [];
  bool _brandFound = false;
  bool _loading = true;
  bool _sending = false;
  String? _error;
  ProductCandidate? _selected;
  String _filter = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialCandidates != null) {
      _candidates = widget.initialCandidates!;
      _brandFound = widget.brandFound ?? _candidates.isNotEmpty;
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await ProductMatchService.fetchCandidates(widget.brand, widget.product);
      if (!mounted) return;
      setState(() {
        _candidates = r.candidates;
        _brandFound = r.brandFound;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  List<ProductCandidate> get _visible {
    if (_filter.isEmpty) return _candidates;
    final f = _filter.toLowerCase();
    return _candidates
        .where((c) => '${c.product.productName} ${c.product.company} ${c.product.brand}'
            .toLowerCase()
            .contains(f))
        .toList();
  }

  Future<void> _confirm() async {
    final chosen = _selected;
    if (chosen == null) return;
    setState(() => _sending = true);
    FeedbackResult? fb;
    try {
      fb = await ProductMatchService.sendFeedback(
        readBrand: widget.brand,
        readProduct: widget.product,
        chosenProductId: chosen.product.id,
        source: widget.source,
        imageBytes: widget.imageBytes,
      );
    } catch (_) {
      // Gagal simpan tidak menghalang pengguna melihat status halal
    }
    if (!mounted) return;
    Navigator.pop(context);
    if (!widget.parentContext.mounted) return;
    Navigator.push(
      widget.parentContext,
      MaterialPageRoute(
        builder: (_) => HalalStatusScreen(
          product: chosen.product,
          votes: fb?.votes ?? chosen.votes + 1,
          caution: chosen.needsCaution,
        ),
      ),
    );
  }

  Future<void> _notInList() async {
    setState(() => _sending = true);
    try {
      await ProductMatchService.sendFeedback(
        readBrand: widget.brand,
        readProduct: widget.product,
        notInList: true,
        source: widget.source,
        imageBytes: widget.imageBytes,
      );
    } catch (_) {}
    if (!mounted) return;
    Navigator.pop(context);
    if (!widget.parentContext.mounted) return;
    showDialog(
      context: widget.parentContext,
      builder: (ctx) => AlertDialog(
        icon: Icon(Icons.info_outline, color: Colors.orange.shade700),
        title: const Text('Terima kasih'),
        content: const Text(
          'Maklum balas anda direkodkan dan membantu SMART menjadi lebih tepat.\n\n'
          'Produk ini tidak dapat disahkan dari direktori JAKIM. Ini tidak semestinya '
          'bermaksud tidak halal — semak logo halal pada pembungkusan '
          '(guna "Scan Logo Halal").',
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final readLabel = '${widget.brand} ${widget.product}'.trim();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(
        children: [
          // ── Pemegang + tajuk ──────────────────────────────
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade400,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Produk mana yang anda lihat?',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text.rich(TextSpan(children: [
                  TextSpan(text: 'AI membaca: ', style: TextStyle(color: Colors.grey.shade600)),
                  TextSpan(text: readLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
                ])),
                const SizedBox(height: 2),
                Text('Pilihan anda membantu SMART mengenal produk ini dengan lebih tepat.',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
              ],
            ),
          ),
          if (_candidates.length > 6)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: TextField(
                decoration: InputDecoration(
                  hintText: 'Tapis senarai…',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onChanged: (v) => setState(() => _filter = v.trim()),
              ),
            ),
          const Divider(height: 16),

          // ── Kandungan ─────────────────────────────────────
          Expanded(child: _buildBody(scroll, primary)),

          // ── Butang bawah ──────────────────────────────────
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _sending || _loading ? null : _notInList,
                      style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: const Text('Tiada dalam senarai'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _selected == null || _sending ? null : _confirm,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Text('Sahkan pilihan'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(ScrollController scroll, Color primary) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red)),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Cuba lagi')),
          ]),
        ),
      );
    }
    if (_candidates.isEmpty) {
      return ListView(controller: scroll, padding: const EdgeInsets.all(24), children: [
        Icon(Icons.search_off_rounded, size: 56, color: Colors.grey.shade400),
        const SizedBox(height: 12),
        Text(
          'Brand "${widget.brand}" tidak dijumpai dalam direktori halal JAKIM.',
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          'Produk import mungkin disahkan oleh badan halal luar negara. '
          'Semak logo halal pada pembungkusan dengan "Scan Logo Halal".',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
        ),
      ]);
    }

    final items = _visible;
    final showBrandWarning = !_brandFound || items.any((c) => c.needsCaution);
    return ListView.builder(
      controller: scroll,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      itemCount: items.length + (showBrandWarning ? 1 : 0),
      itemBuilder: (context, i) {
        if (showBrandWarning && i == 0) return _cautionBanner();
        final c = items[i - (showBrandWarning ? 1 : 0)];
        final selected = _selected?.product.id == c.product.id;
        final expired = isHalalExpired(c.product.expiry);
        return Card(
          elevation: selected ? 3 : 0.5,
          margin: const EdgeInsets.symmetric(vertical: 4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: selected ? primary : Colors.grey.shade300, width: selected ? 2 : 1),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _selected = c),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                      color: selected ? primary : Colors.grey),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.product.productName.isNotEmpty ? c.product.productName : c.product.company,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text(c.product.company,
                            style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                        const SizedBox(height: 6),
                        Wrap(spacing: 6, runSpacing: 4, children: [
                          if (c.product.brand.isNotEmpty) _chip(c.product.brand, Colors.blueGrey),
                          if (c.votes > 0)
                            _chip('✓ ${c.votes} pengguna pilih', Colors.green.shade700),
                          if (c.needsCaution) _chip('Brand tidak tepat', Colors.orange.shade800),
                          if (expired) _chip('Sijil tamat ${c.product.expiry}', Colors.red.shade700),
                        ]),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _cautionBanner() => Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.orange.shade200),
        ),
        child: Row(children: [
          Icon(Icons.warning_amber_rounded, color: Colors.orange.shade800, size: 20),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Sesetengah padanan tidak tepat. Pastikan nama syarikat dan produk '
              'sama dengan pada pembungkusan sebelum memilih.',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ]),
      );

  Widget _chip(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Text(text, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600)),
      );
}

/// Format tarikh JAKIM: "DD/MM/YYYY". Format pelik → dianggap belum tamat.
bool isHalalExpired(String expiry) {
  try {
    final p = expiry.split('/');
    if (p.length != 3) return false;
    return DateTime(int.parse(p[2]), int.parse(p[1]), int.parse(p[0])).isBefore(DateTime.now());
  } catch (_) {
    return false;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Halaman status halal untuk produk yang DIPILIH pengguna
// ─────────────────────────────────────────────────────────────────────────────
class HalalStatusScreen extends StatelessWidget {
  final HalalProduct product;
  final int votes;
  final bool caution;

  const HalalStatusScreen({super.key, required this.product, this.votes = 0, this.caution = false});

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final expired = isHalalExpired(product.expiry);
    final bannerColor = expired ? Colors.red.shade700 : const Color(0xFF1B7A4B);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Status Halal'),
        backgroundColor: primary,
        foregroundColor: Colors.white,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: bannerColor, borderRadius: BorderRadius.circular(16)),
            child: Column(children: [
              Icon(expired ? Icons.event_busy_rounded : Icons.verified_rounded,
                  color: Colors.white, size: 48),
              const SizedBox(height: 8),
              Text(
                expired ? 'SIJIL HALAL TELAH TAMAT' : 'DALAM DIREKTORI HALAL JAKIM',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold, letterSpacing: 1),
              ),
              const SizedBox(height: 4),
              Text(
                expired
                    ? 'Tamat pada ${product.expiry}. Semak status terkini di halal.gov.my'
                    : 'Sah sehingga ${product.expiry.isNotEmpty ? product.expiry : "-"}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ]),
          ),
          if (votes > 0) ...[
            const SizedBox(height: 12),
            Row(children: [
              Icon(Icons.groups_rounded, size: 18, color: Colors.green.shade700),
              const SizedBox(width: 6),
              Text('$votes pengguna memadankan produk ini',
                  style: TextStyle(color: Colors.green.shade800, fontSize: 13)),
            ]),
          ],
          if (caution) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.shade200),
              ),
              child: const Text(
                'Padanan brand tidak tepat. Pastikan nama syarikat di bawah sama '
                'dengan yang tertera pada pembungkusan.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          const SizedBox(height: 20),
          _row(Icons.inventory_2, 'Produk', product.productName),
          _row(Icons.label, 'Brand', product.brand),
          _row(Icons.business, 'Syarikat', product.company),
          _row(Icons.category, 'Kategori', product.category),
          _row(Icons.badge, 'Kod Syarikat', product.compCode),
          _row(Icons.location_on, 'Alamat', product.address),
          const SizedBox(height: 8),
          Text(
            'Maklumat daripada direktori halal JAKIM. Sentiasa pastikan logo halal '
            'tertera pada pembungkusan.',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
          ),
        ],
      ),
    );
  }

  Widget _row(IconData icon, String label, String value) {
    if (value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: const Color(0xFF1B7A4B), size: 22),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(color: Colors.grey, fontSize: 12)),
            const SizedBox(height: 2),
            Text(value, style: const TextStyle(fontSize: 15)),
          ]),
        ),
      ]),
    );
  }
}
