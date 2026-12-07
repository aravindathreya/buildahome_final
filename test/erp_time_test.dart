import 'package:flutter_test/flutter_test.dart';
import 'package:buildAhome/services/erp_time.dart';

void main() {
  group('ERP UTC to IST', () {
    test('value with no zone is UTC and gets +5:30', () {
      expect(formatErpUtcAsIst('2026-12-05 12:18:20'), '05 Dec 2026, 05:48 PM');
      expect(formatErpUtcAsIst('2026-12-05T06:27:46'), '05 Dec 2026, 11:57 AM');
    });

    test('value with Z or an offset is converted from its own zone', () {
      expect(formatErpUtcAsIst('2026-12-05T06:27:46Z'), '05 Dec 2026, 11:57 AM');
      expect(formatErpUtcAsIst('2026-12-05T11:57:46+05:30'),
          '05 Dec 2026, 11:57 AM');
    });

    test('crosses midnight into the next IST day', () {
      expect(formatErpUtcAsIst('2026-12-05 20:00:00'), '06 Dec 2026, 01:30 AM');
    });

    test('custom pattern and bad input', () {
      expect(formatErpUtcAsIst('2026-12-05 12:18:20', pattern: 'hh:mm a'),
          '05:48 PM');
      expect(formatErpUtcAsIst('05 Dec 2026, 11:57'), '05 Dec 2026, 11:57');
      expect(erpUtcToIstDateTime(''), isNull);
      expect(erpUtcToIstDateTime('not a date'), isNull);
    });
  });
}
