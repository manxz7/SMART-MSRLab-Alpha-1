// Ujian untuk module dikongsi "Produk mana yang anda lihat?"
// Jalankan: flutter test test/product_picker_test.dart

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:smart_sandbox/main.dart';
import 'package:smart_sandbox/services/product_match_service.dart';
import 'package:smart_sandbox/widgets/product_picker_sheet.dart';

Map<String, dynamic> _record(int id, String name,
        {String brand = 'LIPTON', String expiry = '15/02/2099', int votes = 0, String type = 'brand_exact'}) =>
    {
      'id': id,
      'category': 'Produk',
      'comp_code': 'COMP-1',
      'company': 'LIPTON TEAS AND INFUSIONS MALAYSIA SDN BHD',
      'brand': brand,
      'product_name': name,
      'address': null, // API boleh hantar null — mesti tidak crash
      'expiry': expiry,
      'votes': votes,
      'match_type': type,
    };

Future<void> _openPicker(WidgetTester tester, List<ProductCandidate> candidates, {bool brandFound = true}) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => openProductPicker(
              context,
              brand: 'Lipton',
              product: 'Ekstra Kaw',
              source: 'scan_product',
              initialCandidates: candidates,
              brandFound: brandFound,
            ),
            child: const Text('buka'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('buka'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    gPrefs = await SharedPreferences.getInstance();
  });

  group('ScanResult.fromJson', () {
    test('server baharu: baca candidates + suggested', () {
      final r = ScanResult.fromJson({
        'vision_result': {'brand': 'Lipton', 'product': 'Ekstra Kaw'},
        'ocr_texts': [],
        'halal_records': [],
        'detection_method': 'vision',
        'brand_found': true,
        'candidates': [_record(1, 'A'), _record(2, 'B', votes: 3)],
        'suggested': _record(2, 'B', votes: 3),
      });
      expect(r.hasCandidateData, isTrue);
      expect(r.brandFound, isTrue);
      expect(r.candidates.length, 2);
      expect(r.suggested!.votes, 3);
      expect(r.visionBrand, 'Lipton');
    });

    test('server lama: tiada candidates → guna paparan lama', () {
      final r = ScanResult.fromJson({
        'vision_result': {'brand': 'Lipton'},
        'halal_records': [_record(1, 'A')],
        'detection_method': 'vision',
      });
      expect(r.hasCandidateData, isFalse);
      expect(r.halalRecords.length, 1);
    });
  });

  testWidgets('pilih produk → halaman status halal', (tester) async {
    await _openPicker(tester, [
      ProductCandidate.fromJson(_record(305373, 'UNCANG TEKO TEH PEK KATERING EKSTRA KAW', votes: 3)),
      ProductCandidate.fromJson(_record(305372, 'UNCANG TEKO TEH EXTRA STRONG EKSTRA KAW')),
    ]);

    expect(find.text('Produk mana yang anda lihat?'), findsOneWidget);
    expect(find.text('✓ 3 pengguna pilih'), findsOneWidget);

    // Butang sahkan tidak aktif sebelum memilih
    final confirm = find.widgetWithText(ElevatedButton, 'Sahkan pilihan');
    expect(tester.widget<ElevatedButton>(confirm).onPressed, isNull);

    await tester.tap(find.text('UNCANG TEKO TEH EXTRA STRONG EKSTRA KAW'));
    await tester.pump();
    expect(tester.widget<ElevatedButton>(confirm).onPressed, isNotNull);

    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(find.byType(HalalStatusScreen), findsOneWidget);
    expect(find.text('DALAM DIREKTORI HALAL JAKIM'), findsOneWidget);
    expect(find.text('UNCANG TEKO TEH EXTRA STRONG EKSTRA KAW'), findsOneWidget);
  });

  testWidgets('padanan tidak tepat → banner amaran', (tester) async {
    await _openPicker(tester, [
      ProductCandidate.fromJson(_record(1, 'KREP KOPIKO', brand: '', type: 'product_name')),
    ], brandFound: false);
    expect(find.textContaining('Sesetengah padanan tidak tepat'), findsOneWidget);
    expect(find.text('Brand tidak tepat'), findsOneWidget);
  });

  testWidgets('tiada calon → mesej tidak dijumpai', (tester) async {
    await _openPicker(tester, [], brandFound: false);
    expect(find.textContaining('tidak dijumpai dalam direktori halal JAKIM'), findsOneWidget);
  });

  testWidgets('sijil tamat → amaran merah', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: HalalStatusScreen(
        product: HalalProduct.fromJson(_record(9, 'PRODUK LAMA', expiry: '01/01/2020')),
      ),
    ));
    expect(find.text('SIJIL HALAL TELAH TAMAT'), findsOneWidget);
  });
}
