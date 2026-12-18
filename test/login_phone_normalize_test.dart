import 'package:buildAhome/Skin2/loginPage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LoginScreenNewState.normalizePhoneNumber', () {
    test('normalizes Indian 10/11/12-digit numbers to +91', () {
      expect(LoginScreenNewState.normalizePhoneNumber('9876543210'), '+919876543210');
      expect(LoginScreenNewState.normalizePhoneNumber('09876543210'), '+919876543210');
      expect(LoginScreenNewState.normalizePhoneNumber('+91 98765 43210'), '+919876543210');
    });

    test('preserves 9-digit and explicit international numbers', () {
      expect(LoginScreenNewState.normalizePhoneNumber('564793294'), '564793294');
      expect(LoginScreenNewState.normalizePhoneNumber('+996564793294'), '+996564793294');
      expect(LoginScreenNewState.normalizePhoneNumber('+996 564 793 294'), '+996564793294');
      expect(LoginScreenNewState.normalizePhoneNumber('996564793294'), '+996564793294');
      expect(LoginScreenNewState.normalizePhoneNumber('+6581234567'), '+6581234567');
      expect(LoginScreenNewState.normalizePhoneNumber('81234567'), '81234567');
      expect(LoginScreenNewState.normalizePhoneNumber('4155552671'), '4155552671');
      expect(LoginScreenNewState.normalizePhoneNumber('+14155552671'), '+14155552671');
    });

    test('rejects empty, too short, and too long inputs', () {
      expect(LoginScreenNewState.normalizePhoneNumber(''), isNull);
      expect(LoginScreenNewState.normalizePhoneNumber('12345'), isNull);
      expect(LoginScreenNewState.normalizePhoneNumber('1234567890123456'), isNull);
    });
  });
}
