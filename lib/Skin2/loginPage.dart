// Built in packages
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Custom dart files
import '../AdminDashboard.dart';
import '../UserHome.dart';
import '../app_theme.dart';
import '../chat_v1/chat_v1_api.dart';
import '../services/app_deep_link_service.dart';
import '../services/client_generation_service.dart';
import '../services/push/notification_permission_controller.dart';
import '../services/push/push_notification_service.dart';
import '../services/screen_capture_policy.dart';
import '../services/data_provider.dart';
import '../services/offline/offline_upload_queue.dart';
import '../services/profile_picture_service.dart';
import '../widgets/offline_upload_banner.dart';
import '../widgets/opening_project_splash.dart';

class LoginScreenNew extends StatefulWidget {
  /// Set by [AppLogout] so a freshly logged-out session never auto-opens
  /// the previous user's home while prefs are still settling.
  static bool preferFreshLogin = false;

  @override
  LoginScreenNewState createState() => LoginScreenNewState();
}

class LoginScreenNewState extends State<LoginScreenNew>
    with TickerProviderStateMixin {
  static const Color _navy = AppTheme.navy;
  static Color get _muted => AppTheme.isDark
      ? const Color(0xFFA8B3C7)
      : const Color(0xFF4B5870);
  static Color get _border =>
      AppTheme.isDark ? const Color(0xFF334155) : AppTheme.lightBorder;
  static Color get _formText =>
      AppTheme.isDark ? const Color(0xFFF8FAFC) : AppTheme.lightTextPrimary;
  static const String _authBase = 'https://office1.buildahome.in';

  static const bool kTestOtp = bool.fromEnvironment('TEST_OTP');
  static const int _otpLength = 6;
  static const int _resendCooldownSeconds = 30;

  var showLoginForm = false;
  var showSplash = true;
  var imageContainerShrinked = false;
  var showPhoneField = false;
  var showOtpField = false;
  var formBeingSubmitted = false;
  var showPhoneError = false;
  var showOtpError = false;
  String? errorMessage;

  final phoneFocusNode = FocusNode();
  final phoneTextController = TextEditingController();
  final List<TextEditingController> _otpControllers =
      List.generate(_otpLength, (_) => TextEditingController());
  late final List<FocusNode> _otpFocusNodes;

  String? _normalizedPhone;
  Timer? _resendTimer;
  int _resendSecondsLeft = 0;

  static const Color _splashBackground = Color(0xFFD1D1D1);
  static const String _splashAsset =
      'assets/images/buildahome_splash_android_720.jpg';
  static const Duration _minSplashDuration = Duration(seconds: 3);

  late AnimationController _formFadeController;
  late Animation<double> _formFade;
  /// App-launch splash only — not project/attendance/login-success handoffs.
  late final Future<void> _minSplashFuture;

  /// Destination mounted under the splash so it loads while branding shows.
  Widget? _preloadedDestination;
  final GlobalKey _destinationKey = GlobalKey();
  Completer<void>? _destinationReady;
  Timer? _splashWatchdog;
  bool _splashHandoffStarted = false;
  Object? _startupPrepError;

  @override
  void initState() {
    super.initState();
    OfflineUploadBannerHost.enterAuthScreen();
    _minSplashFuture = Future<void>.delayed(_minSplashDuration);

    _otpFocusNodes = List.generate(
      _otpLength,
      (index) => FocusNode(
        onKeyEvent: (_, event) => _onOtpKeyEvent(index, event),
      ),
    );

    _formFadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _formFade = CurvedAnimation(
      parent: _formFadeController,
      curve: Curves.easeOutCubic,
    );

    checkIfAlreadyLoggedIn();
  }

  @override
  void dispose() {
    OfflineUploadBannerHost.leaveAuthScreen();
    unawaited(OfflineUploads.instance.refresh());
    _splashWatchdog?.cancel();
    DataProvider().releaseStartupLoads();
    _resendTimer?.cancel();
    _formFadeController.dispose();
    phoneFocusNode.dispose();
    phoneTextController.dispose();
    for (final c in _otpControllers) {
      c.dispose();
    }
    for (final f in _otpFocusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _exitSplash() async {
    // Let home/task fetches start only after the splash can no longer cover
    // a stalled UI isolate.
    DataProvider().releaseStartupLoads();
    if (!mounted || !showSplash) return;
    // Cut only — never fade/zoom. Fading lets the destination show through
    // at the top and looks like the splash jumped upward.
    setState(() {
      showSplash = false;
    });
    // Splash was covering the home. Ask now so the system dialog is visible.
    unawaited(NotificationPermissionController.instance.promptOnAppOpen());
  }

  Future<void> _revealLoginForm() async {
    if (!mounted) return;
    // Remove splash first so login never peeks through underneath.
    await _exitSplash();
    if (!mounted) return;
    setState(() {
      showLoginForm = true;
    });
    await _formFadeController.forward(from: 0);
  }

  void _markDestinationReady() {
    final ready = _destinationReady;
    if (ready != null && !ready.isCompleted) {
      ready.complete();
    }
  }

  bool _startupSessionExpired(Object? error) {
    final text = error?.toString().toLowerCase() ?? '';
    return text.contains('unauthorized') || text.contains('api token');
  }

  Future<void> _waitForDestinationReady() async {
    final ready = _destinationReady;
    if (ready == null) return;
    try {
      await ready.future.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // Still hand off — better to show a partial shell than hang on splash.
    }
  }

  Future<void> _promotePreloadedDestination() async {
    final destination = _preloadedDestination;
    if (!mounted || destination == null) {
      await _revealLoginForm();
      return;
    }

    await _exitSplash();
    if (!mounted) {
      ProfilePictureService.startupHandoffInProgress = false;
      return;
    }

    // Same GlobalKey widget moves from under-splash into the route, keeping State.
    await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      PageRouteBuilder(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, animation, secondaryAnimation) => destination,
      ),
      (route) => false,
    );
    ProfilePictureService.startupHandoffInProgress = false;
    await AppDeepLinkService.instance.onAppReady();
    await PushNotificationService.instance.markAppReady();
  }

  void _armSplashWatchdog() {
    _splashWatchdog?.cancel();
    _splashWatchdog = Timer(const Duration(seconds: 8), () {
      if (!mounted || !showSplash || _splashHandoffStarted) return;
      debugPrint('[Login] splash watchdog — leaving splash');
      unawaited(_finishLoggedInSplash());
    });
  }

  Future<void> _finishLoggedInSplash() async {
    if (_splashHandoffStarted || !mounted) return;
    _splashHandoffStarted = true;
    _splashWatchdog?.cancel();
    if (_startupSessionExpired(_startupPrepError)) {
      if (mounted) {
        setState(() => _preloadedDestination = null);
      }
      await _revealLoginForm();
      return;
    }
    await _promotePreloadedDestination();
  }

  checkIfAlreadyLoggedIn() async {
    try {
      await _checkIfAlreadyLoggedIn();
    } catch (e, stack) {
      debugPrint('[Login] startup failed, leaving splash: $e\n$stack');
      _splashWatchdog?.cancel();
      DataProvider().releaseStartupLoads();
      if (mounted && showSplash && !_splashHandoffStarted) {
        _splashHandoffStarted = true;
        await _revealLoginForm();
      }
    }
  }

  Future<void> _checkIfAlreadyLoggedIn() async {
    if (LoginScreenNew.preferFreshLogin) {
      LoginScreenNew.preferFreshLogin = false;
      // Don't wait on prefs here — AppLogout clears them after navigation.
      // Leave prompts suppressed until the next successful login.
      ProfilePictureService.picturePathNotifier.value = null;
      await _minSplashFuture;
      await _revealLoginForm();
      return;
    }

    SharedPreferences prefs = await SharedPreferences.getInstance();
    var username = prefs.getString('username');
    var role = prefs.getString('role');
    var token = prefs.getString('api_token');

    if (username != null &&
        username.isNotEmpty &&
        token != null &&
        token.isNotEmpty) {
      if (mounted) {
        setState(() {
          showLoginForm = false;
          showSplash = true;
        });
      }
      ProfilePictureService.onLoggedIn();
      ProfilePictureService.startupHandoffInProgress = true;
      unawaited(ProfilePictureService.getStoredPath());

      final isClient = (role ?? '').trim().toLowerCase() == 'client';

      // Keep project/task fetches off the UI isolate until the splash can
      // dismiss. Parsing those payloads here used to freeze "Loading".
      DataProvider().holdStartupLoads();
      _armSplashWatchdog();

      // Generation is small. Project and task bodies stay held until handoff.
      final prepFuture = ClientGenerationService.instance.ensureLoaded();

      _destinationReady = Completer<void>();
      final destination = isClient
          ? Home(key: _destinationKey, onReady: _markDestinationReady)
          : AdminDashboard(key: _destinationKey, onReady: _markDestinationReady);
      if (mounted) {
        setState(() {
          _preloadedDestination = destination;
        });
      }

      // Missing project, sales SOP, timeline, or generation data must not
      // hold the splash. Those calls keep running after the handoff.
      // A dead session that fails before the handoff still returns to login.
      unawaited(prepFuture.then<void>((_) {}, onError: (Object e, StackTrace _) {
        _startupPrepError = e;
        debugPrint('[Login] Home prep failed, continuing past splash: $e');
      }));
      await Future.wait<void>([
        _minSplashFuture,
        _waitForDestinationReady(),
      ]);
      if (!mounted) return;
      await _finishLoggedInSplash();
    } else {
      await _minSplashFuture;
      await _revealLoginForm();
    }
  }

  Future<void> _openAppScreen(Widget destination) async {
    _dismissKeyboard();

    // Exit login form first so the handoff is always visible.
    if (showLoginForm && _formFadeController.value > 0) {
      await _formFadeController.reverse();
    } else if (showSplash) {
      await _exitSplash();
      if (!mounted) return;
    }
    if (!mounted) return;

    await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      PageRouteBuilder(
        pageBuilder: (context, animation, secondaryAnimation) => destination,
        transitionDuration: const Duration(milliseconds: 520),
        reverseTransitionDuration: const Duration(milliseconds: 320),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final fade = CurvedAnimation(
            parent: animation,
            curve: const Interval(0.0, 0.7, curve: Curves.easeOutCubic),
          );
          final slide = Tween<Offset>(
            begin: const Offset(0.18, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          ));
          return FadeTransition(
            opacity: fade,
            child: SlideTransition(
              position: slide,
              child: child,
            ),
          );
        },
      ),
      (route) => false,
    );
    ProfilePictureService.startupHandoffInProgress = false;
    await AppDeepLinkService.instance.onAppReady();
    await PushNotificationService.instance.markAppReady();
  }

  Future<void> _openClientHomeWithWelcome() async {
    _dismissKeyboard();
    if (showLoginForm && _formFadeController.value > 0) {
      await _formFadeController.reverse();
    } else if (showSplash) {
      await _exitSplash();
      if (!mounted) return;
    }
    if (!mounted) return;

    final prefs = await SharedPreferences.getInstance();
    final projectName = (prefs.getString('project_name') ??
            prefs.getString('client_name') ??
            prefs.getString('username') ??
            '')
        .trim();

    await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      PageRouteBuilder(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        opaque: true,
        pageBuilder: (context, animation, secondaryAnimation) =>
            OpeningProjectGate(
          projectName: projectName,
          prepare: () => DataProvider().openHome(force: false),
          child: Home(),
        ),
      ),
      (route) => false,
    );
    ProfilePictureService.startupHandoffInProgress = false;
    await AppDeepLinkService.instance.onAppReady();
    await PushNotificationService.instance.markAppReady();
  }

  /// Normalize phone input: Indian numbers -> +91XXXXXXXXXX, explicit international
  /// (+/00) -> +<digits>, and bare national international numbers (7-10 digits)
  /// stay as bare digits for backend country resolution.
  static String? normalizePhoneNumber(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final hasPlus = trimmed.startsWith('+');
    final digitsOnly = trimmed.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.isEmpty) return null;

    var explicitIntl = hasPlus;
    var cleaned = digitsOnly;
    if (!hasPlus && cleaned.startsWith('00') && cleaned.length >= 9) {
      explicitIntl = true;
      cleaned = cleaned.substring(2);
    }

    if (explicitIntl) {
      if (cleaned.length >= 8 && cleaned.length <= 15) {
        return '+$cleaned';
      }
      return null;
    }

    if (cleaned.length == 10 && RegExp(r'^[6-9]\d{9}$').hasMatch(cleaned)) {
      return '+91$cleaned';
    }
    if (cleaned.length == 11 &&
        cleaned.startsWith('0') &&
        RegExp(r'^[6-9]\d{9}$').hasMatch(cleaned.substring(1))) {
      return '+91${cleaned.substring(1)}';
    }
    if (cleaned.length >= 11 && cleaned.length <= 15) {
      return '+$cleaned';
    }
    if (cleaned.length >= 7 && cleaned.length <= 10) {
      return cleaned;
    }
    return null;
  }

  String? normalizePhone(String raw) => normalizePhoneNumber(raw);

  String getCTAButtonText() {
    if (showOtpField) return 'Verify & sign in';
    if (showPhoneField) return 'Send OTP';
    return 'Get started';
  }

  Future<void> setSharedPrefs({
    required String username,
    required String role,
    required dynamic userId,
    required String? apiToken,
    String? phone,
    String? email,
    String? accessLevel,
    String? profilePicture,
  }) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('username', username);
    await prefs.setString('role', role);
    await prefs.setString('userId', userId.toString());
    await prefs.setString('user_id', userId.toString());
    await prefs.setString('api_token', apiToken?.toString().trim() ?? '');
    if (phone != null && phone.isNotEmpty) {
      await prefs.setString('phone', phone);
    }
    if (email != null && email.isNotEmpty) {
      await prefs.setString('email', email);
    }
    if (accessLevel != null && accessLevel.isNotEmpty) {
      await prefs.setString('access_level', accessLevel);
    }
    // Login verify `user.profile_picture` is the source of truth for whether
    // a picture is set (prompt on app start when missing/empty).
    // Treat API placeholders like "null" as missing so the prompt still shows.
    if (ProfilePictureService.isValidPath(profilePicture)) {
      debugPrint('[Login] profile_picture from API: $profilePicture');
      await ProfilePictureService.savePath(profilePicture!.trim());
    } else {
      debugPrint(
        '[Login] no valid profile_picture from API '
        '(raw=${profilePicture ?? 'null'}) — will prompt after home',
      );
      await ProfilePictureService.clearStored();
    }
    ProfilePictureService.onLoggedIn();
    await ScreenCapturePolicy.apply();
    unawaited(PushNotificationService.instance.syncTokenForCurrentUser());
  }

  void _startResendCooldown() {
    _resendTimer?.cancel();
    setState(() => _resendSecondsLeft = _resendCooldownSeconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendSecondsLeft <= 1) {
        timer.cancel();
        setState(() => _resendSecondsLeft = 0);
      } else {
        setState(() => _resendSecondsLeft -= 1);
      }
    });
  }

  void _clearOtpFields() {
    for (final c in _otpControllers) {
      c.clear();
    }
  }

  String _currentOtp() {
    return _otpControllers.map((c) => c.text).join();
  }

  Future<void> sendOtp({bool isResend = false}) async {
    final normalized = normalizePhone(phoneTextController.text);
    if (normalized == null) {
      setState(() {
        showPhoneError = true;
        errorMessage = 'Enter a valid phone number';
        formBeingSubmitted = false;
      });
      return;
    }

    setState(() {
      formBeingSubmitted = true;
      showPhoneError = false;
      showOtpError = false;
      errorMessage = null;
      _normalizedPhone = normalized;
    });

    try {
      final Map<String, dynamic> payload = {
        'phone_number': normalized,
        'debugger': kDebugMode || kTestOtp,
      };

      final response = await http
          .post(
            Uri.parse('$_authBase/api/auth/send-whatsapp-otp'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 25));

      Map<String, dynamic>? body;
      try {
        body = jsonDecode(response.body) as Map<String, dynamic>?;
      } catch (_) {
        body = null;
      }

      if (response.statusCode == 200 && (body?['success'] == true)) {
        setState(() {
          formBeingSubmitted = false;
          showPhoneField = false;
          showOtpField = true;
          imageContainerShrinked = true;
          if (!isResend) _clearOtpFields();
        });
        _startResendCooldown();
        Future.delayed(const Duration(milliseconds: 120), () {
          if (mounted) _otpFocusNodes.first.requestFocus();
        });
        return;
      }

      String message;
      switch (response.statusCode) {
        case 400:
          message = body?['message']?.toString() ?? 'Invalid phone number';
          break;
        case 404:
          message = body?['message']?.toString() ?? 'User not found';
          break;
        case 502:
          message = body?['message']?.toString() ??
              'Failed to send OTP. Please try again later.';
          break;
        default:
          message = body?['message']?.toString() ??
              'Unable to send OTP. Please try again.';
      }

      setState(() {
        formBeingSubmitted = false;
        showPhoneError = !showOtpField;
        showOtpError = showOtpField;
        errorMessage = message;
        if (!isResend) {
          showPhoneField = true;
          showOtpField = false;
        }
      });
    } catch (e) {
      setState(() {
        formBeingSubmitted = false;
        showPhoneError = !showOtpField;
        showOtpError = showOtpField;
        errorMessage = 'Network error. Please try again.';
      });
    }
  }

  Future<void> verifyOtpAndLogin() async {
    final phone = _normalizedPhone ?? normalizePhone(phoneTextController.text);
    final otp = _currentOtp();

    if (phone == null) {
      setState(() {
        showOtpError = true;
        errorMessage = 'Invalid phone number';
        formBeingSubmitted = false;
      });
      return;
    }
    if (otp.length != _otpLength) {
      setState(() {
        showOtpError = true;
        errorMessage = 'Enter the 6-digit OTP';
        formBeingSubmitted = false;
      });
      return;
    }

    setState(() {
      formBeingSubmitted = true;
      showOtpError = false;
      errorMessage = null;
    });

    try {
      final response = await http
          .post(
            Uri.parse('$_authBase/api/auth/verify-whatsapp-otp'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({
              'phone_number': phone,
              'otp': otp,
              if (kTestOtp) 'debugger': true,
            }),
          )
          .timeout(const Duration(seconds: 25));

      Map<String, dynamic>? body;
      try {
        body = jsonDecode(response.body) as Map<String, dynamic>?;
      } catch (_) {
        body = null;
      }

      if (response.statusCode == 200 &&
          body != null &&
          (body['success'] == true || body['token'] != null)) {
        // Persist ERP session cookie for Chat V1 (/api/v1/chat + Socket.IO).
        try {
          // ignore: avoid_dynamic_calls
          await ChatV1Api.instance.captureLoginCookies(response);
        } catch (_) {}

        final token = body['token']?.toString();
        final user = body['user'] is Map
            ? Map<String, dynamic>.from(body['user'] as Map)
            : <String, dynamic>{};

        final role = user['role']?.toString() ?? '';
        final name = user['name']?.toString() ??
            user['email']?.toString() ??
            phoneTextController.text.trim();
        final userId = user['user_id'] ?? user['id'] ?? '';

        await setSharedPrefs(
          username: name,
          role: role,
          userId: userId,
          apiToken: token,
          phone: user['phone']?.toString() ?? phone,
          email: user['email']?.toString(),
          accessLevel: user['access_level']?.toString(),
          profilePicture: user['profile_picture']?.toString(),
        );

        // Cache Client project / sales_sop context for Chat V1 (DOC + General).
        String? projectId;
        try {
          final prefs = await SharedPreferences.getInstance();
          final sopId = (user['sales_sop_id'] ??
                  user['sop_id'] ??
                  user['sales_sop_project_id'] ??
                  body['sales_sop_id'])
              ?.toString()
              .trim();
          projectId = (user['project_id'] ??
                  user['converted_project_id'] ??
                  user['erp_project_id'] ??
                  user['projectId'] ??
                  body['project_id'] ??
                  body['converted_project_id'] ??
                  body['erp_project_id'] ??
                  (user['project'] is Map
                      ? (user['project'] as Map)['id']
                      : null))
              ?.toString()
              .trim();
          final clientName =
              (user['client_name'] ?? user['project_name'] ?? user['name'])
                  ?.toString()
                  .trim();
          final projectNumber = (user['project_code'] ??
                  user['project_number'] ??
                  body['project_code'] ??
                  body['project_number'] ??
                  (user['project'] is Map
                      ? ((user['project'] as Map)['project_code'] ??
                          (user['project'] as Map)['project_number'])
                      : null))
              ?.toString()
              .trim();
          if (sopId != null &&
              sopId.isNotEmpty &&
              sopId.toLowerCase() != 'null') {
            await prefs.setString('sales_sop_id', sopId);
            DataProvider().clientSalesSopId = sopId;
          }
          if (projectId != null &&
              projectId.isNotEmpty &&
              projectId.toLowerCase() != 'null') {
            await prefs.setString('project_id', projectId);
            if (sopId != null &&
                sopId.isNotEmpty &&
                sopId.toLowerCase() != 'null') {
              await prefs.setString('sales_sop_erp_project_id', projectId);
            }
          } else {
            projectId = null;
          }
          if (projectNumber != null &&
              projectNumber.isNotEmpty &&
              projectNumber.toLowerCase() != 'null') {
            await DataProvider().persistProjectNumber(projectNumber);
          }
          final projectName = (user['project_name'] ??
                  body['project_name'] ??
                  user['client_name'] ??
                  body['client_name'])
              ?.toString()
              .trim();
          if (projectName != null &&
              projectName.isNotEmpty &&
              projectName.toLowerCase() != 'null') {
            await prefs.setString('project_name', projectName);
          }
          if (role.trim().toLowerCase() == 'client' &&
              clientName != null &&
              clientName.isNotEmpty) {
            await prefs.setString('client_name', clientName);
          }
        } catch (_) {}

        // OTP verify often omits project_id for legacy clients — resolve it
        // after navigation so Home is not blocked on fallback APIs.
        if (role.trim().toLowerCase() == 'client') {
          unawaited(DataProvider().ensureClientProjectSelected(
            loginPayload: {
              ...body,
              'user': user,
            },
          ));
        }

        if ((projectId == null || projectId.isEmpty) &&
            role.trim().toLowerCase() == 'client') {
          debugPrint(
              '[Login] Client login missing project_id. user keys=${user.keys.toList()} body keys=${body.keys.toList()}');
        }

        await ClientGenerationService.instance.applyFromPayload(
          {
            ...body,
            ...user,
          },
          projectId: projectId,
        );
        unawaited(ClientGenerationService.instance.refresh(
          projectId: projectId,
          userId: userId.toString(),
          extraPayload: {
            ...body,
            ...user,
          },
        ));

        unawaited(DataProvider().initializeData(force: true));

        if (!mounted) return;
        if (role == 'Client') {
          await _openClientHomeWithWelcome();
        } else {
          await _openAppScreen(AdminDashboard());
        }
        return;
      }

      String message;
      final apiMessage = body?['message']?.toString() ?? '';
      if (response.statusCode == 404) {
        message = apiMessage.isNotEmpty ? apiMessage : 'User not found';
      } else if (response.statusCode == 400) {
        if (apiMessage.toLowerCase().contains('expired')) {
          message = 'OTP expired. Please request a new one.';
        } else if (apiMessage.toLowerCase().contains('phone')) {
          message = apiMessage;
        } else {
          message = apiMessage.isNotEmpty ? apiMessage : 'Invalid OTP';
        }
      } else {
        message = apiMessage.isNotEmpty
            ? apiMessage
            : 'Unable to verify OTP. Please try again.';
      }

      setState(() {
        formBeingSubmitted = false;
        showOtpError = true;
        errorMessage = message;
      });
      // Keep keyboard/focus on OTP so backspace can correct without re-tapping.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !showOtpField) return;
        _focusOtpBox(_otpLength - 1);
      });
    } catch (e) {
      setState(() {
        formBeingSubmitted = false;
        showOtpError = true;
        errorMessage = 'Network error. Please try again.';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !showOtpField) return;
        _focusOtpBox(_otpLength - 1);
      });
    }
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
  }

  void _goBackToIntro() {
    if (formBeingSubmitted) return;
    _dismissKeyboard();
    setState(() {
      imageContainerShrinked = false;
      showPhoneField = false;
      showOtpField = false;
      showPhoneError = false;
      showOtpError = false;
      errorMessage = null;
      _clearOtpFields();
    });
  }

  Widget _backRow({required String label, required VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          children: [
            Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 14,
              color: _formText,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: _formText,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _animatedStep({required Widget child}) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 420),
        reverseDuration: const Duration(milliseconds: 300),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final slide = Tween<Offset>(
            begin: const Offset(0.16, 0.04),
            end: Offset.zero,
          ).animate(CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          ));
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: slide,
              child: child,
            ),
          );
        },
        layoutBuilder: (currentChild, previousChildren) {
          return Stack(
            alignment: Alignment.topCenter,
            children: <Widget>[
              ...previousChildren,
              if (currentChild != null) currentChild,
            ],
          );
        },
        child: child,
      ),
    );
  }

  Widget _animatedLabel({
    required String text,
    required TextStyle style,
  }) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 360),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.2),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: Text(
        text,
        key: ValueKey<String>(text),
        style: style,
      ),
    );
  }

  void _onPrimaryTap() {
    if (formBeingSubmitted) return;

    if (!imageContainerShrinked) {
      setState(() {
        imageContainerShrinked = true;
        showPhoneField = true;
        errorMessage = null;
      });
      // Wait for step animation before opening the keyboard.
      Future.delayed(const Duration(milliseconds: 420), () {
        if (mounted) phoneFocusNode.requestFocus();
      });
      return;
    }

    if (showPhoneField) {
      if (phoneTextController.text.trim().isEmpty ||
          normalizePhone(phoneTextController.text) == null) {
        setState(() {
          showPhoneError = true;
          errorMessage = 'Enter a valid phone number';
        });
        phoneFocusNode.requestFocus();
        return;
      }
      sendOtp();
      return;
    }

    if (showOtpField) {
      verifyOtpAndLogin();
    }
  }

  void _clearOtpErrorState() {
    if (!showOtpError && errorMessage == null) return;
    setState(() {
      showOtpError = false;
      errorMessage = null;
    });
  }

  void _focusOtpBox(int index) {
    final i = index.clamp(0, _otpLength - 1);
    final node = _otpFocusNodes[i];
    node.requestFocus();
    final text = _otpControllers[i].text;
    _otpControllers[i].selection = TextSelection(
      baseOffset: 0,
      extentOffset: text.length,
    );
  }

  /// Backspace on an empty box clears the previous digit and moves focus.
  KeyEventResult _onOtpKeyEvent(int index, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.backspace) {
      return KeyEventResult.ignored;
    }
    if (_otpControllers[index].text.isNotEmpty) {
      return KeyEventResult.ignored;
    }
    if (index <= 0) return KeyEventResult.ignored;

    _otpControllers[index - 1].clear();
    _focusOtpBox(index - 1);
    _clearOtpErrorState();
    return KeyEventResult.handled;
  }

  void _onOtpChanged(int index, String value) {
    if (value.length > 1) {
      // Paste support
      final digits = value.replaceAll(RegExp(r'\D'), '');
      for (var i = 0; i < _otpLength; i++) {
        _otpControllers[i].text =
            i < digits.length ? digits[i] : '';
      }
      final focusIndex =
          digits.length >= _otpLength ? _otpLength - 1 : digits.length;
      _focusOtpBox(focusIndex);
      _clearOtpErrorState();
      if (digits.length >= _otpLength) {
        verifyOtpAndLogin();
      }
      return;
    }

    if (value.isEmpty) {
      // Digit cleared — step back so the next backspace edits the previous box.
      if (index > 0) {
        _focusOtpBox(index - 1);
      }
      _clearOtpErrorState();
      return;
    }

    if (index < _otpLength - 1) {
      _focusOtpBox(index + 1);
    }
    _clearOtpErrorState();
    if (_currentOtp().length == _otpLength) {
      verifyOtpAndLogin();
    }
  }

  InputDecoration _fieldDecoration({
    required String hint,
    required IconData icon,
    Widget? suffix,
    String? prefixText,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        color: _muted,
        fontWeight: FontWeight.w500,
      ),
      prefixIcon: Icon(icon, color: _formText),
      prefixText: prefixText,
      prefixStyle: TextStyle(
        color: _formText,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
      suffixIcon: suffix,
      filled: true,
      fillColor: AppTheme.darkBackgroundPrimaryLight,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: _border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: _border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _navy, width: 1.5),
      ),
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    );
  }

  Widget _errorRow(String message) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, left: 4),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 16, color: Colors.red[600]),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: Colors.red[600],
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _otpInputRow() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: List.generate(_otpLength, (index) {
        return SizedBox(
          width: 46,
          height: 54,
          child: TextField(
            controller: _otpControllers[index],
            focusNode: _otpFocusNodes[index],
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _formText,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(_otpLength),
            ],
            decoration: InputDecoration(
              filled: true,
              fillColor: AppTheme.darkBackgroundPrimaryLight,
              contentPadding: EdgeInsets.zero,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: _border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: showOtpError ? Colors.red.shade300 : _border,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _navy, width: 1.5),
              ),
            ),
            onChanged: (value) => _onOtpChanged(index, value),
            onSubmitted: (_) => _dismissKeyboard(),
            onTapOutside: (_) => _dismissKeyboard(),
            onTap: () {
              _otpControllers[index].selection = TextSelection(
                baseOffset: 0,
                extentOffset: _otpControllers[index].text.length,
              );
            },
          ),
        );
      }),
    );
  }

  String get _maskedPhone {
    final phone = _normalizedPhone ?? phoneTextController.text.trim();
    if (phone.length < 4) return phone;
    final last4 = phone.substring(phone.length - 4);
    return '••••••$last4';
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;
    // Keep branding (logo / title) fully on solid navy.
    // Extra buffer avoids gaps while header content animates.
    final headerHeight =
        imageContainerShrinked ? topPad + 168 : topPad + 260;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (showSplash && !showLoginForm)
          ? SystemUiOverlayStyle.dark.copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: _splashBackground,
              systemNavigationBarIconBrightness: Brightness.dark,
            )
          : SystemUiOverlayStyle.light,
      child: Scaffold(
      resizeToAvoidBottomInset: !(showSplash && !showLoginForm),
      backgroundColor: (showSplash && !showLoginForm)
          ? _splashBackground
          : AppTheme.darkBackgroundPrimary,
      body: GestureDetector(
        onTap: _dismissKeyboard,
        behavior: HitTestBehavior.translucent,
        child: Stack(
        children: [
          // Preload home/admin under the splash so it paints before handoff.
          if (_preloadedDestination != null)
            Positioned.fill(child: _preloadedDestination!),
          // Solid navy header — avoids white-on-light and muddy fade gradients.
          if (showLoginForm)
            AnimatedPositioned(
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeInOutCubic,
              top: 0,
              left: 0,
              right: 0,
              height: headerHeight,
              child: Container(
                decoration: const BoxDecoration(
                  color: _navy,
                  borderRadius: BorderRadius.only(
                    bottomLeft: Radius.circular(28),
                    bottomRight: Radius.circular(28),
                  ),
                ),
                child: Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 24, right: 8),
                    child: Icon(
                      Icons.home_work_outlined,
                      size: imageContainerShrinked ? 120 : 160,
                      color: Colors.white.withValues(alpha: 0.06),
                    ),
                  ),
                ),
              ),
            ),
          if (showLoginForm)
            FadeTransition(
              opacity: _formFade,
              child: SafeArea(
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: EdgeInsets.fromLTRB(20, topPad > 0 ? 8 : 20, 20, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSize(
                      duration: const Duration(milliseconds: 420),
                      curve: Curves.easeInOutCubic,
                      alignment: Alignment.topLeft,
                      clipBehavior: Clip.hardEdge,
                      child: Column(
                        key: ValueKey<String>(
                          imageContainerShrinked
                              ? (showOtpField ? 'otp-header' : 'phone-header')
                              : 'intro-header',
                        ),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.asset(
                            'assets/images/LOGO WHITE.png',
                            height: imageContainerShrinked ? 36 : 44,
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.high,
                            errorBuilder: (_, __, ___) => const Text(
                              'buildAhome',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 26,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            imageContainerShrinked
                                ? (showOtpField
                                    ? 'Verify WhatsApp OTP'
                                    : 'Welcome back')
                                : 'Building homes,\nbeautifully managed.',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: imageContainerShrinked ? 22 : 28,
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                              letterSpacing: -0.4,
                            ),
                          ),
                          if (!imageContainerShrinked) ...[
                            const SizedBox(height: 8),
                            Text(
                              'Sign in with WhatsApp OTP to track projects and site progress.',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.72),
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                      decoration: BoxDecoration(
                        color: AppTheme.darkBackgroundSecondary,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: _border),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x14000000),
                            blurRadius: 24,
                            offset: Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _animatedLabel(
                            text: showOtpField
                                ? 'Enter OTP'
                                : showPhoneField
                                    ? 'Phone number'
                                    : 'Kick off',
                            style: TextStyle(
                              color: _formText,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          _animatedLabel(
                            text: showOtpField
                                ? 'We sent a 6-digit code to $_maskedPhone on WhatsApp'
                                : showPhoneField
                                    ? 'Use the mobile number linked to your account'
                                    : 'Verify your number to access your workspace',
                            style: TextStyle(
                              color: _muted,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 18),
                          _animatedStep(
                            child: showPhoneField
                                ? Column(
                                    key: const ValueKey('phone'),
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      _backRow(
                                        label: 'Back',
                                        onTap: formBeingSubmitted
                                            ? null
                                            : _goBackToIntro,
                                      ),
                                      TextField(
                                        controller: phoneTextController,
                                        focusNode: phoneFocusNode,
                                        keyboardType: TextInputType.phone,
                                        textInputAction: TextInputAction.done,
                                        onSubmitted: (_) => _dismissKeyboard(),
                                        onTapOutside: (_) =>
                                            _dismissKeyboard(),
                                        inputFormatters: [
                                          FilteringTextInputFormatter.allow(
                                            RegExp(r'[0-9+\s-]'),
                                          ),
                                          LengthLimitingTextInputFormatter(22),
                                        ],
                                        style: TextStyle(
                                          color: _formText,
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                        ),
                                        decoration: _fieldDecoration(
                                          hint: '9876543210',
                                          icon: Icons.phone_iphone_rounded,
                                        ),
                                      ),
                                      if (showPhoneError &&
                                          errorMessage != null)
                                        _errorRow(errorMessage!),
                                    ],
                                  )
                                : showOtpField
                                    ? Column(
                                        key: const ValueKey('otp'),
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          _backRow(
                                            label: 'Change phone number',
                                            onTap: formBeingSubmitted
                                                ? null
                                                : () {
                                                    _dismissKeyboard();
                                                    setState(() {
                                                      showOtpField = false;
                                                      showPhoneField = true;
                                                      showOtpError = false;
                                                      errorMessage = null;
                                                      _clearOtpFields();
                                                    });
                                                  },
                                          ),
                                          _otpInputRow(),
                                          if (showOtpError &&
                                              errorMessage != null)
                                            _errorRow(errorMessage!),
                                          const SizedBox(height: 14),
                                          Row(
                                            children: [
                                              const Icon(
                                                Icons.chat_rounded,
                                                size: 16,
                                                color: Color(0xFF25D366),
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  'OTP sent via WhatsApp',
                                                  style: TextStyle(
                                                    color: _muted,
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                              TextButton(
                                                onPressed: (_resendSecondsLeft >
                                                            0 ||
                                                        formBeingSubmitted)
                                                    ? null
                                                    : () =>
                                                        sendOtp(isResend: true),
                                                style: TextButton.styleFrom(
                                                  foregroundColor: _formText,
                                                  disabledForegroundColor:
                                                      _muted,
                                                  padding: EdgeInsets.zero,
                                                  minimumSize: Size.zero,
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                                child: Text(
                                                  _resendSecondsLeft > 0
                                                      ? 'Resend in ${_resendSecondsLeft}s'
                                                      : 'Resend OTP',
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      )
                                    : const SizedBox.shrink(
                                        key: ValueKey('intro'),
                                      ),
                          ),
                          const SizedBox(height: 18),
                          SizedBox(
                            width: double.infinity,
                            child: Material(
                              color: formBeingSubmitted
                                  ? AppTheme.navy.withValues(alpha: 0.7)
                                  : AppTheme.navy,
                              borderRadius: BorderRadius.circular(14),
                              child: InkWell(
                                onTap:
                                    formBeingSubmitted ? null : _onPrimaryTap,
                                borderRadius: BorderRadius.circular(14),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 16),
                                  child: formBeingSubmitted
                                      ? const Center(
                                          child: SpinKitRing(
                                            color: Colors.white,
                                            size: 20,
                                            lineWidth: 2,
                                          ),
                                        )
                                      : Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Text(
                                              getCTAButtonText(),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w700,
                                                fontSize: 15.5,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Icon(
                                              showOtpField
                                                  ? Icons.verified_user_outlined
                                                  : Icons.arrow_forward_rounded,
                                              color: Colors.white,
                                              size: 18,
                                            ),
                                          ],
                                        ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Center(
                      child: Text(
                        'Need help? Contact your project coordinator.',
                        style: TextStyle(
                          color: _muted,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ),
            ),
          if (showSplash)
            Positioned.fill(
              child: ColoredBox(
                color: _splashBackground,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Static, centered — matches Android launch_background gravity.
                    // Slight overscale + clip hides residual JPEG edge seams that
                    // otherwise read as a faint rectangle against the gray field.
                    Center(
                      child: ClipRect(
                        child: SizedBox(
                          width: MediaQuery.sizeOf(context).width,
                          height: MediaQuery.sizeOf(context).height * 0.72,
                          child: Center(
                            child: AspectRatio(
                            aspectRatio: 1,
                            // Feather the JPEG edges into the gray field: the art's
                            // border pixels drift (205-214) from #D1D1D1, which reads
                            // as a faint rectangle.
                            child: ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: (r) => const RadialGradient(
                              radius: 0.5,
                              colors: [Colors.white, Colors.white, Colors.transparent],
                              stops: [0, 0.86, 1],
                            ).createShader(r),
                            child: Image.asset(
                              _splashAsset,
                              fit: BoxFit.fill,
                              alignment: Alignment.center,
                              filterQuality: FilterQuality.high,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => const Text(
                                'buildAhome',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 28,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 24,
                      right: 24,
                      bottom: MediaQuery.paddingOf(context).bottom + 36,
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Color(0xFF4A4A4A),
                            ),
                          ),
                          SizedBox(width: 10),
                          Text(
                            'Loading',
                            style: TextStyle(
                              color: Color(0xFF4A4A4A),
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
      ),
    ),
    );
  }
}
