import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/stitch_theme.dart';
import 'reminder_notifications.dart';

/// Asks Google Play whether a newer Billket is published. If so, posts a phone
/// notification (once per new version) and shows an "Update now" prompt
/// (once per app run). Silent when Play is not available, e.g. on an APK
/// installed by hand. Never throws.
class AppUpdateChecker {
  AppUpdateChecker._();

  static bool _checkedThisRun = false;
  static const _notifiedKey = 'app_update.notified_version_code';

  static bool get _supported {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid && !Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  static Future<void> checkAndPrompt(BuildContext context) async {
    if (_checkedThisRun || !_supported) return;
    _checkedThisRun = true;
    try {
      final info = await InAppUpdate.checkForUpdate();
      if (info.updateAvailability != UpdateAvailability.updateAvailable) return;

      final code = info.availableVersionCode ?? 0;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getInt(_notifiedKey) != code) {
        await prefs.setInt(_notifiedKey, code);
        await ReminderNotifications.instance.showUpdateAvailable(code > 0 ? 'build $code' : 'a new version');
      }

      if (!context.mounted) return;
      final update = await showDialog<bool>(
        context: context,
        builder: (ctx) => const _UpdateDialog(),
      );
      if (update != true) return;

      if (info.immediateUpdateAllowed) {
        await InAppUpdate.performImmediateUpdate();
      } else if (info.flexibleUpdateAllowed) {
        final r = await InAppUpdate.startFlexibleUpdate();
        if (r == AppUpdateResult.success) await InAppUpdate.completeFlexibleUpdate();
      } else {
        await launchUrl(
          Uri.parse('https://play.google.com/store/apps/details?id=com.billket.app'),
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (e) {
      debugPrint('[Update] check skipped: $e');
    }
  }
}

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog();

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(vertical: 22),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [StitchColors.primary, Color(0xFF4F46E5)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: const Icon(Icons.system_update_rounded, color: Colors.white, size: 44),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 6),
            child: Column(
              children: [
                const Text(
                  'New version available',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                ),
                const SizedBox(height: 8),
                const Text(
                  'A newer Billket is on Google Play with fixes and improvements. '
                  'Update now to get them; your data stays as it is.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, height: 1.45, color: StitchColors.textSecondary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Later'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: StitchColors.primary,
                      minimumSize: const Size.fromHeight(46),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () => Navigator.of(context).pop(true),
                    child: const Text('Update now', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        ],
      )),
    );
  }
}
