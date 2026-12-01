import 'package:flutter/material.dart';
import '../app_theme.dart';
import 'mobile_quick_actions.dart';
import 'mobile_quick_actions_service.dart';

/// Features that existed on the client dashboard in commit `440e62a`
/// ("Mac changes", Nov 2025). Everything else is treated as not-yet-ready
/// for legacy clients.
class LegacyClientFeatures {
  LegacyClientFeatures._();

  /// Working tiles for a legacy client, in the original dashboard order.
  static const List<String> allowedTitles = [
    'Client Portal',
    'For me',
    'Payments',
    'Upgrades and Additions Cost',
    'NT Payments',
    'Non Tender Payments',
    'Documents',
    'Profile',
    'Upload proof',
    'Gallery',
    'Project Gallery',
    'Updates',
    'Request Drawings',
    'Project Timeline',
    'My tasks',
    'My Tasks',
    'Tasks',
    'Slots',
    'Site Visit Reports',
    'Upcoming visits',
  ];

  /// Newer client-facing tiles that stay visible but are not opened.
  static const List<String> comingSoonTitles = [
    'Client Information',
    'Upload payment proofs',
    '3D House Tour',
    'Chat',
    'Project Status',
  ];

  static const String comingSoonMessage = 'Feature coming soon';

  /// True when [title] is an action an admin enabled for the Old Project
  /// Home in Mobile -> Quick Actions (`project_home_old`). A configured
  /// action is always allowed, for any role, so [allowedTitles] only decides
  /// the not-configured fallback.
  static bool isConfiguredByQuickActions(String? title) {
    final normalized = _normalize(title);
    if (normalized.isEmpty) return false;
    const surface = MobileQuickActionSurface.projectHomeOld;
    final snapshot = MobileQuickActionsService.instance.snapshot(surface);
    if (snapshot == null || !snapshot.configured) return false;
    for (final rawKey in snapshot.actionKeys) {
      final canonical = canonicalizeMobileQuickActionKey(rawKey);
      if (canonical.isEmpty) continue;
      final configuredTitle =
          flutterTitleForMobileQuickAction(surface, canonical);
      if (configuredTitle != null &&
          _normalize(configuredTitle) == normalized) {
        return true;
      }
    }
    return false;
  }

  static bool isAllowed(String? title) {
    final normalized = _normalize(title);
    if (normalized.isEmpty) return false;
    if (allowedTitles.any((item) => _normalize(item) == normalized)) {
      return true;
    }
    if (isConfiguredByQuickActions(title)) return true;
    if (normalized.contains('non tender') ||
        normalized == 'nt payments' ||
        normalized.contains('upgrades and additions') ||
        normalized.contains('upgrades and additions') || normalized.contains('upwind additions')) {
      return true;
    }
    if (normalized == 'latest updates' || normalized.startsWith('payments')) {
      return true;
    }
    return false;
  }

  static String _normalize(String? title) {
    return (title ?? '').trim().toLowerCase();
  }
}

Future<void> showFeatureComingSoon(
  BuildContext context, {
  String? featureName,
}) {
  final subtitle = (featureName != null && featureName.trim().isNotEmpty)
      ? '${featureName.trim()} will be available soon.'
      : 'This feature will be available soon.';

  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          LegacyClientFeatures.comingSoonMessage,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: AppTheme.darkTextPrimary,
          ),
        ),
        content: Text(
          subtitle,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Color(0xFF5B6578),
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(
              'OK',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: AppTheme.darkTextPrimary,
              ),
            ),
          ),
        ],
      );
    },
  );
}
