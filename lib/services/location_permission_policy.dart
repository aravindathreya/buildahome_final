/// Decides when the staff dashboard should show the system location dialog.
class LocationPermissionPolicy {
  static bool isGrantedStatusName(String statusName) {
    final name = statusName.toLowerCase();
    return name.contains('granted') || name.contains('limited');
  }

  /// The OS will still present Allow / Don't allow. A permanent denial or a
  /// restriction cannot show that dialog, so the profile setting opens the
  /// system page instead.
  static bool shouldRequestSystemDialog({
    required String permissionStatusName,
  }) {
    final name = permissionStatusName.toLowerCase();
    if (isGrantedStatusName(name)) return false;
    if (name.contains('permanent') || name.contains('restricted')) {
      return false;
    }
    return true;
  }
}
