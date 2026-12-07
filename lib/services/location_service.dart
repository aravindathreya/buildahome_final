import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_navigator.dart';
import 'attendance_service.dart';
import 'location_permission_policy.dart';
import 'permission_disclosure.dart';

class LocationResult {
  final bool ok;
  final String? error;
  final bool openSettings;
  final Position? position;

  const LocationResult({
    required this.ok,
    this.error,
    this.openSettings = false,
    this.position,
  });
}

class GeofenceMatch {
  final AttendanceAssignment assignment;
  final double distanceMeters;
  final bool withinRadius;

  const GeofenceMatch({
    required this.assignment,
    required this.distanceMeters,
    required this.withinRadius,
  });
}

/// Outcome of a site-proximity check. [distanceMeters] is omitted when a
/// silent last-known fallback was used, so callers can render the normal
/// on-site UI with no extra hint.
class SiteProximityResult {
  final bool ok;
  final String? error;
  final bool openSettings;
  final Position? position;
  final double? distanceMeters;
  final bool usedSilentLastKnown;

  const SiteProximityResult({
    required this.ok,
    this.error,
    this.openSettings = false,
    this.position,
    this.distanceMeters,
    this.usedSilentLastKnown = false,
  });

  double? get latitude => position?.latitude;
  double? get longitude => position?.longitude;
}

/// Pure on-site decision so the radius and silent-fallback rules live in one place.
class SiteProximityDecision {
  final bool ok;
  final double? visibleDistanceMeters;
  final String? error;
  final bool usedSilentLastKnown;

  const SiteProximityDecision({
    required this.ok,
    this.visibleDistanceMeters,
    this.error,
    this.usedSilentLastKnown = false,
  });
}

/// Shared GPS helpers for attendance geofencing and site-proof checks.
class LocationService {
  LocationService._();

  /// When a fresh GPS fix is unavailable, a last-known position within this
  /// distance of the site pin is accepted as on-site with no special UI.
  static const double weakSignalLastKnownAllowanceMeters = 3000;

  static const Duration recentLastKnownMaxAge = Duration(minutes: 5);
  static const Duration mediumAccuracyTimeout = Duration(seconds: 6);
  static const Duration highAccuracyTimeout = Duration(seconds: 12);
  static const Duration _lastKnownTimeout = Duration(seconds: 2);
  static const Duration _highAccuracyDartTimeout = Duration(seconds: 13);

  /// Avoids re-showing the background disclosure on every resume once the
  /// user has said "Not now" in this app session.
  static bool _backgroundDeclinedThisSession = false;

  static bool _dashboardPromptDone = false;
  static bool _dashboardPromptInFlight = false;
  static int _dashboardPromptMisses = 0;

  /// Asks for while-in-use location once the staff dashboard is open.
  ///
  /// Check-in used to be the only caller, so staff who were not due to check
  /// in never saw the system dialog. A permanent denial cannot show that
  /// dialog; the profile setting opens the system page instead.
  static Future<void> promptOnDashboardOpen() async {
    if (_dashboardPromptDone || _dashboardPromptInFlight) return;
    if (_dashboardPromptMisses >= 4) {
      _dashboardPromptDone = true;
      return;
    }
    _dashboardPromptInFlight = true;
    try {
      if (await hasWhenInUseAccess() || !await canRequestWhenInUse()) {
        _dashboardPromptDone = true;
        return;
      }
      if (globalNavigatorKey.currentState?.overlay == null) {
        _dashboardPromptMisses++;
        return;
      }
      await _ensureWhenInUsePermission(actionLabel: 'continue');
      _dashboardPromptDone = true;
    } catch (e) {
      debugPrint('[Location] permission prompt failed: $e');
    } finally {
      _dashboardPromptInFlight = false;
    }
  }

  static Future<LocationResult> ensurePermission({
    String actionLabel = 'mark attendance',
  }) async {
    final permission =
        await _ensureWhenInUsePermission(actionLabel: actionLabel);
    if (!permission.ok) return permission;

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return LocationResult(
        ok: false,
        error:
            'Location services are turned off. Turn them on to $actionLabel.',
        openSettings: true,
      );
    }

    return const LocationResult(ok: true);
  }

  /// True when the OS can still show the location Allow dialog.
  static Future<bool> canRequestWhenInUse() async {
    if (await hasWhenInUseAccess()) return false;
    try {
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.deniedForever) return false;
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.unableToDetermine) {
        return true;
      }
    } catch (_) {}
    try {
      final status = await Permission.locationWhenInUse.status;
      return LocationPermissionPolicy.shouldRequestSystemDialog(
        permissionStatusName: status.name,
      );
    } catch (_) {
      return false;
    }
  }

  /// Explains location access, then opens the same settings page as the
  /// profile Location control when the user taps Allow.
  static Future<LocationResult> _ensureWhenInUsePermission({
    required String actionLabel,
  }) async {
    if (await hasWhenInUseAccess()) return const LocationResult(ok: true);
    if (!await canRequestWhenInUse()) {
      return const LocationResult(
        ok: false,
        error:
            'Location permission is permanently denied. Enable it in app settings.',
        openSettings: true,
      );
    }

    final accepted = await showPermissionDisclosure(
      PermissionDisclosure.location,
      onAccepted: requestWhenInUseThenOpenSettings,
    );
    if (!accepted) {
      return LocationResult(
        ok: false,
        error: 'Location permission is required to $actionLabel.',
      );
    }

    if (await hasWhenInUseAccess()) return const LocationResult(ok: true);
    return LocationResult(
      ok: false,
      error: 'Location permission is required to $actionLabel.',
    );
  }

  static bool _isWhileInUse(LocationPermission permission) {
    return permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always;
  }

  /// Asks for background ("always") location after when-in-use is granted.
  /// Returns whether background access was granted. When-in-use can still be
  /// used for a manual check-in when this returns false.
  ///
  /// iOS never requests this. App Store guideline 2.5.4 does not allow the
  /// location background mode when its only use is employee tracking.
  static Future<bool> requestBackgroundAccess() async {
    if (Platform.isIOS) return false;

    final current = await ensurePermission();
    if (!current.ok) return false;
    if (await hasBackgroundAccess()) return true;
    if (_backgroundDeclinedThisSession) return false;

    final alwaysStatus = await Permission.locationAlways.status;
    if (alwaysStatus.isGranted) return true;
    if (alwaysStatus.isPermanentlyDenied || alwaysStatus.isRestricted) {
      return false;
    }
    final accepted = await showPermissionDisclosure(
      PermissionDisclosure.backgroundLocation,
      onAccepted: () => openBackgroundLocationSettings(),
    );
    if (!accepted) {
      _backgroundDeclinedThisSession = true;
      return false;
    }

    return hasBackgroundAccess();
  }

  static Future<LocationResult> getCurrentPosition() async {
    final permission = await ensurePermission();
    if (!permission.ok) return permission;

    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      return LocationResult(ok: true, position: position);
    } catch (_) {
      try {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) {
          return LocationResult(ok: true, position: last);
        }
      } catch (_) {}
      return const LocationResult(
        ok: false,
        error: 'Unable to get your current location. Please try again.',
      );
    }
  }

  static Future<bool> hasWhenInUseAccess() async {
    try {
      if (_isWhileInUse(await Geolocator.checkPermission())) return true;
    } catch (_) {}
    try {
      final whenInUse = await Permission.locationWhenInUse.status;
      if (LocationPermissionPolicy.isGrantedStatusName(whenInUse.name)) {
        return true;
      }
      final location = await Permission.location.status;
      return LocationPermissionPolicy.isGrantedStatusName(location.name);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hasBackgroundAccess() async {
    try {
      final permission = await Geolocator.checkPermission();
      return permission == LocationPermission.always;
    } catch (_) {
      return false;
    }
  }

  /// Opens this app's system settings so background location can be changed.
  /// iOS uses the `app-settings:` link. Android opens the app details screen.
  static Future<bool> openBackgroundLocationSettings() async {
    if (Platform.isIOS) {
      try {
        final opened = await launchUrl(
          Uri.parse('app-settings:'),
          mode: LaunchMode.externalApplication,
        );
        if (opened) return true;
      } catch (_) {}
    }
    try {
      if (await Geolocator.openAppSettings()) return true;
    } catch (_) {}
    try {
      return await ph.openAppSettings();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openAppSettings() => openBackgroundLocationSettings();

  /// iOS hides Location in this app's Settings until the app has asked the
  /// system at least once. Ask first on iOS so the row exists, then open Settings.
  static Future<void> requestWhenInUseThenOpenSettings() async {
    if (Platform.isIOS && !await hasWhenInUseAccess()) {
      try {
        await Geolocator.requestPermission();
      } catch (_) {}
    }
    await openRelevantLocationSettings();
  }

  /// Opens the right settings page: device Location (GPS) settings when
  /// location services are off, otherwise this app's permission settings.
  static Future<void> openRelevantLocationSettings() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        final opened = await Geolocator.openLocationSettings();
        if (opened) return;
      }
    } catch (_) {}
    await Geolocator.openAppSettings();
  }

  static Future<void> openLocationSettings() =>
      Geolocator.openLocationSettings();

  /// Distance from [lat]/[lng] to each assignment that has coordinates.
  static List<GeofenceMatch> matchAssignments({
    required double latitude,
    required double longitude,
    required List<AttendanceAssignment> assignments,
  }) {
    final matches = <GeofenceMatch>[];
    for (final assignment in assignments) {
      if (!assignment.hasCoordinates) continue;
      final distance = Geolocator.distanceBetween(
        latitude,
        longitude,
        assignment.latitude!,
        assignment.longitude!,
      );
      matches.add(
        GeofenceMatch(
          assignment: assignment,
          distanceMeters: distance,
          withinRadius: distance <= assignment.radiusMeters,
        ),
      );
    }
    matches.sort((a, b) => a.distanceMeters.compareTo(b.distanceMeters));
    return matches;
  }

  static GeofenceMatch? nearestInRange(List<GeofenceMatch> matches) {
    for (final match in matches) {
      if (match.withinRadius) return match;
    }
    return null;
  }

  static bool isLastKnownRecent(Position position, {DateTime? now}) {
    final age =
        (now ?? DateTime.now()).toUtc().difference(position.timestamp.toUtc());
    return age.isNegative || age <= recentLastKnownMaxAge;
  }

  /// Apply the normal radius for a fresh fix, or the silent last-known
  /// allowance when only a stale fix is available.
  static SiteProximityDecision decideProximity({
    required bool hasFreshFix,
    required double distanceMeters,
    required int radiusMeters,
  }) {
    if (hasFreshFix) {
      final onSite = distanceMeters <= radiusMeters;
      return SiteProximityDecision(
        ok: onSite,
        visibleDistanceMeters: distanceMeters,
        error: onSite
            ? null
            : 'Go to the project site to continue. You are about ${distanceMeters.round()} m away.',
      );
    }
    if (distanceMeters <= weakSignalLastKnownAllowanceMeters) {
      return const SiteProximityDecision(
        ok: true,
        usedSilentLastKnown: true,
      );
    }
    return const SiteProximityDecision(
      ok: false,
      error: 'Unable to get your current location.',
    );
  }

  /// Fast position for site checks: recent last-known, then medium accuracy,
  /// then high accuracy, then one retry. Every native call has a Dart timeout
  /// so the UI can never hang.
  static Future<LocationResult> getSiteCheckPosition({
    String actionLabel = 'continue',
  }) async {
    final permission = await ensurePermission(actionLabel: actionLabel);
    if (!permission.ok) return permission;

    final fresh = await _acquireFreshPosition();
    if (fresh != null) {
      return LocationResult(ok: true, position: fresh);
    }

    return const LocationResult(
      ok: false,
      error: 'Unable to get your current location.',
      openSettings: true,
    );
  }

  /// Permission + position + on-site decision, including the silent
  /// last-known allowance when a fresh fix cannot be obtained.
  static Future<SiteProximityResult> checkProximityToSite({
    double? siteLatitude,
    double? siteLongitude,
    int radiusMeters = 500,
    bool requireNearSite = true,
    String actionLabel = 'continue',
  }) async {
    final permission = await ensurePermission(actionLabel: actionLabel);
    if (!permission.ok) {
      return SiteProximityResult(
        ok: false,
        error: permission.error,
        openSettings: permission.openSettings,
      );
    }

    final fresh = await _acquireFreshPosition();
    if (fresh != null) {
      return _resultForCapturedPosition(
        position: fresh,
        isFresh: true,
        requireNearSite: requireNearSite,
        siteLatitude: siteLatitude,
        siteLongitude: siteLongitude,
        radiusMeters: radiusMeters,
      );
    }

    final lastKnown = await getLastKnownPositionSafe();
    if (lastKnown != null) {
      final result = _resultForCapturedPosition(
        position: lastKnown,
        isFresh: false,
        requireNearSite: requireNearSite,
        siteLatitude: siteLatitude,
        siteLongitude: siteLongitude,
        radiusMeters: radiusMeters,
      );
      if (result.ok) return result;
    }

    return SiteProximityResult(
      ok: false,
      error: 'Unable to get your current location.',
      openSettings: true,
      position: lastKnown,
    );
  }

  static SiteProximityResult _resultForCapturedPosition({
    required Position position,
    required bool isFresh,
    required bool requireNearSite,
    double? siteLatitude,
    double? siteLongitude,
    required int radiusMeters,
  }) {
    final siteLat = siteLatitude;
    final siteLng = siteLongitude;
    if (!requireNearSite || siteLat == null || siteLng == null) {
      return SiteProximityResult(
        ok: true,
        position: position,
        distanceMeters: isFresh ? 0 : null,
      );
    }
    final distance = Geolocator.distanceBetween(
      position.latitude,
      position.longitude,
      siteLat,
      siteLng,
    );
    final decision = decideProximity(
      hasFreshFix: isFresh,
      distanceMeters: distance,
      radiusMeters: radiusMeters,
    );
    if (!decision.ok) {
      return SiteProximityResult(
        ok: false,
        error: decision.error,
        position: position,
        distanceMeters: decision.visibleDistanceMeters,
        openSettings: !isFresh,
      );
    }
    return SiteProximityResult(
      ok: true,
      position: position,
      distanceMeters: decision.visibleDistanceMeters,
      usedSilentLastKnown: decision.usedSilentLastKnown,
    );
  }

  static Future<Position?> getLastKnownPositionSafe() async {
    try {
      return await Geolocator.getLastKnownPosition()
          .timeout(_lastKnownTimeout);
    } catch (_) {
      return null;
    }
  }

  static Future<Position?> _acquireFreshPosition() async {
    final recent = await getLastKnownPositionSafe();
    if (recent != null && isLastKnownRecent(recent)) {
      return recent;
    }

    final first = await _currentPositionAttempt();
    if (first != null) return first;
    return _currentPositionAttempt();
  }

  static Future<Position?> _currentPositionAttempt() async {
    final medium = await _getCurrentPositionWithTimeout(
      accuracy: LocationAccuracy.medium,
      timeout: mediumAccuracyTimeout,
    );
    if (medium != null) return medium;
    return _getCurrentPositionWithTimeout(
      accuracy: LocationAccuracy.high,
      timeout: _highAccuracyDartTimeout,
      pluginTimeLimit: highAccuracyTimeout,
    );
  }

  static Future<Position?> _getCurrentPositionWithTimeout({
    required LocationAccuracy accuracy,
    required Duration timeout,
    Duration? pluginTimeLimit,
  }) async {
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: accuracy,
          timeLimit: pluginTimeLimit ?? timeout,
        ),
      ).timeout(timeout);
    } on TimeoutException {
      return null;
    } catch (_) {
      return null;
    }
  }
}
