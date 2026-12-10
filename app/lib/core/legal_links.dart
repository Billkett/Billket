import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/widgets.dart';

/// Billket's public legal pages. Keep in step with
/// web/src/features/legal/legalConfig.ts and backend/src/services/legal.ts.
/// Override the site with --dart-define=LEGAL_SITE_URL=https://staging.example
/// to test against another deployment.
class LegalLinks {
  LegalLinks._();

  static const String site = String.fromEnvironment('LEGAL_SITE_URL', defaultValue: 'https://billket.com');
  static Uri get privacy => Uri.parse('$site/privacy');
  static Uri get terms => Uri.parse('$site/terms');
  static Uri get accountDeletion => Uri.parse('$site/account-deletion');

  /// Opens [uri] in the browser; tells the person if no browser could open it.
  static Future<void> open(BuildContext context, Uri uri) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      showAppMessage(context, 'Could not open ${uri.toString()}. Open it in your browser.');
    }
  }
}
