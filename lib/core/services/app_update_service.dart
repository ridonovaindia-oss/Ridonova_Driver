import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:in_app_update/in_app_update.dart';

/// Handles Google Play In-App Updates (Android) for the Ridonova Driver App.
///
/// Behavior:
/// - Automatically checks for Play Store updates on launch and when returning to foreground.
/// - Resumes any in-progress immediate update or completes an already-downloaded flexible update.
/// - Prefers Immediate Update when allowed (full-screen Play update + auto-restart),
///   falling back to Flexible Update -> automatic install completion.
/// - Safe no-op on non-Android platforms, debug builds, or sideloaded APKs without Play Store.
class AppUpdateService {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  bool _isChecking = false;
  bool _userDeniedThisSession = false;
  DateTime? _lastCheckAt;
  StreamSubscription<InstallStatus>? _installSub;

  static const Duration _checkCooldown = Duration(minutes: 5);

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Call once on app startup (after first frame).
  Future<void> checkForUpdate({bool force = false}) async {
    if (!_isAndroid) return;
    if (_isChecking) return;

    if (!force && _lastCheckAt != null) {
      final elapsed = DateTime.now().difference(_lastCheckAt!);
      if (elapsed < _checkCooldown) return;
    }

    _isChecking = true;
    _lastCheckAt = DateTime.now();

    try {
      _ensureInstallListener();

      final AppUpdateInfo info = await InAppUpdate.checkForUpdate();

      // 1. If a flexible update already finished downloading, install it now.
      if (info.installStatus == InstallStatus.downloaded) {
        await InAppUpdate.completeFlexibleUpdate();
        return;
      }

      // 2. If an immediate update was interrupted when app went to background, resume it.
      if (info.updateAvailability ==
          UpdateAvailability.developerTriggeredUpdateInProgress) {
        await InAppUpdate.performImmediateUpdate();
        return;
      }

      // 3. New update available on Google Play Store.
      if (info.updateAvailability == UpdateAvailability.updateAvailable) {
        if (_userDeniedThisSession && !force) return;

        if (info.immediateUpdateAllowed) {
          final result = await InAppUpdate.performImmediateUpdate();
          if (result == AppUpdateResult.userDeniedUpdate) {
            _userDeniedThisSession = true;
          }
        } else if (info.flexibleUpdateAllowed) {
          final result = await InAppUpdate.startFlexibleUpdate();
          if (result == AppUpdateResult.success) {
            await InAppUpdate.completeFlexibleUpdate();
          } else if (result == AppUpdateResult.userDeniedUpdate) {
            _userDeniedThisSession = true;
          }
        }
      }
    } catch (e) {
      // Expected on emulators / sideloaded APKs not installed via Google Play.
      debugPrint('AppUpdateService check skipped/unavailable: $e');
    } finally {
      _isChecking = false;
    }
  }

  /// Call on AppLifecycleState.resumed to resume stalled/downloaded updates
  /// or periodically check for new Play Store releases.
  Future<void> onAppResumed() async {
    if (!_isAndroid || _isChecking) return;
    try {
      final info = await InAppUpdate.checkForUpdate();
      if (info.installStatus == InstallStatus.downloaded) {
        await InAppUpdate.completeFlexibleUpdate();
        return;
      }
      if (info.updateAvailability ==
          UpdateAvailability.developerTriggeredUpdateInProgress) {
        await InAppUpdate.performImmediateUpdate();
        return;
      }
    } catch (_) {
      return;
    }
    await checkForUpdate();
  }

  void _ensureInstallListener() {
    if (_installSub != null) return;
    try {
      _installSub = InAppUpdate.installUpdateListener.listen(
        (status) async {
          if (status == InstallStatus.downloaded) {
            try {
              await InAppUpdate.completeFlexibleUpdate();
            } catch (e) {
              debugPrint('AppUpdateService completeFlexibleUpdate error: $e');
            }
          }
        },
        onError: (Object e) {
          debugPrint('AppUpdateService install listener warning: $e');
        },
      );
    } catch (e) {
      debugPrint('AppUpdateService listener attach skipped: $e');
    }
  }

  void dispose() {
    _installSub?.cancel();
    _installSub = null;
  }
}
