import 'package:flutter_test/flutter_test.dart';

import 'package:buildAhome/services/location_permission_policy.dart';

void main() {
  group('LocationPermissionPolicy', () {
    test('asks for the system dialog only while the OS can still show it', () {
      expect(
        LocationPermissionPolicy.shouldRequestSystemDialog(
          permissionStatusName: 'denied',
        ),
        isTrue,
      );
      expect(
        LocationPermissionPolicy.shouldRequestSystemDialog(
          permissionStatusName: 'granted',
        ),
        isFalse,
      );
      expect(
        LocationPermissionPolicy.shouldRequestSystemDialog(
          permissionStatusName: 'limited',
        ),
        isFalse,
      );
      expect(
        LocationPermissionPolicy.shouldRequestSystemDialog(
          permissionStatusName: 'permanentlyDenied',
        ),
        isFalse,
      );
      expect(
        LocationPermissionPolicy.shouldRequestSystemDialog(
          permissionStatusName: 'restricted',
        ),
        isFalse,
      );
    });
  });
}
