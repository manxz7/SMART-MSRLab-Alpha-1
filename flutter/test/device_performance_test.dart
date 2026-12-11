// Ujian semakan prestasi telefon (Live Scan)
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_sandbox/main.dart' show gPrefs;
import 'package:smart_sandbox/widgets/live_scan_guide.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    gPrefs = await SharedPreferences.getInstance();
  });

  test('ambang kelas telefon', () {
    expect(DevicePerformance.classify(18), PerfTier.fast);
    expect(DevicePerformance.classify(50), PerfTier.fast);
    expect(DevicePerformance.classify(85), PerfTier.medium);
    expect(DevicePerformance.classify(200), PerfTier.slow);
  });

  test('abaikan frame awal, keputusan median, disimpan sekali', () {
    final p = DevicePerformance();
    PerfTier? r;
    for (var i = 0; i < 10; i++) {
      r = p.add(500); // frame "memanaskan" — perlahan tetapi diabaikan
    }
    expect(r, isNull);
    for (var i = 0; i < 29; i++) {
      expect(p.add(30), isNull);
    }
    expect(p.add(30), PerfTier.fast);
    expect(p.add(999), isNull, reason: 'keputusan hanya sekali');
    expect(DevicePerformance.savedTier, PerfTier.fast);
    expect(DevicePerformance.savedMs, 30);
  });
}
