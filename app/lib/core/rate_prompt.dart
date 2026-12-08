import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/stitch_theme.dart';
import 'error_reporter.dart';

/// Asks happy users for a Play Store rating, politely:
/// * only after 20 saved bills (they have used the app for real),
/// * shown on Home, never in the middle of billing or printing,
/// * "Later" asks again only after 50 more bills and at least 7 days,
/// * "Rate now" or "No thanks" never asks again; at most 3 asks ever.
class RatePrompt {
  RatePrompt._();

  static const storeUrl = 'https://play.google.com/store/apps/details?id=com.billket.app';
  static const firstAskAfterBills = 20;
  static const againAfterBills = 50;
  static const againAfterDays = 7;
  static const maxAsks = 3;

  static const _kBills = 'rate.bills_saved';
  static const _kDone = 'rate.done';
  static const _kAsks = 'rate.asks';
  static const _kNextAtBills = 'rate.next_at_bills';
  static const _kLastAsked = 'rate.last_asked';

  /// Called after each bill is saved. Never throws.
  static Future<void> billSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kBills, (prefs.getInt(_kBills) ?? 0) + 1);
    } catch (e) {
      ErrorReporter.note(e, where: 'Rate prompt: count');
    }
  }

  /// Whether the prompt is due now (pure rule, for tests).
  static bool isDue({
    required int bills,
    required bool done,
    required int asks,
    required int nextAtBills,
    DateTime? lastAsked,
    DateTime? now,
  }) {
    if (done || asks >= maxAsks) return false;
    if (bills < (asks == 0 ? firstAskAfterBills : nextAtBills)) return false;
    if (lastAsked != null &&
        (now ?? DateTime.now()).difference(lastAsked).inDays < againAfterDays) {
      return false;
    }
    return true;
  }

  /// Shows the prompt on Home when it is due.
  static Future<void> maybeAsk(BuildContext context) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final bills = prefs.getInt(_kBills) ?? 0;
      final asks = prefs.getInt(_kAsks) ?? 0;
      final last = DateTime.tryParse(prefs.getString(_kLastAsked) ?? '');
      if (!isDue(
        bills: bills,
        done: prefs.getBool(_kDone) ?? false,
        asks: asks,
        nextAtBills: prefs.getInt(_kNextAtBills) ?? firstAskAfterBills,
        lastAsked: last,
      )) {
        return;
      }
      await prefs.setInt(_kAsks, asks + 1);
      await prefs.setString(_kLastAsked, DateTime.now().toIso8601String());
      await prefs.setInt(_kNextAtBills, bills + againAfterBills);
      if (!context.mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          icon: const Icon(Icons.star_rounded, color: Color(0xFFF59E0B), size: 44),
          title: const Text('Enjoying Billket?', textAlign: TextAlign.center),
          content: Text(
            'You have made $bills bills with Billket. A quick rating on Google Play helps other '
            'shop owners find us. It takes 10 seconds.',
            textAlign: TextAlign.center,
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, 'never'), child: const Text('No thanks')),
            TextButton(onPressed: () => Navigator.pop(ctx, 'later'), child: const Text('Later')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: StitchColors.primary),
              onPressed: () => Navigator.pop(ctx, 'rate'),
              child: const Text('Rate now'),
            ),
          ],
        ),
      );
      if (choice == 'rate' || choice == 'never') await prefs.setBool(_kDone, true);
      if (choice == 'rate') await openStore();
    } catch (e) {
      ErrorReporter.note(e, where: 'Rate prompt');
    }
  }

  /// Opens Billket's Play Store page (also used by More > Rate Billket).
  static Future<void> openStore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kDone, true);
      final ok = await launchUrl(Uri.parse(storeUrl), mode: LaunchMode.externalApplication);
      if (!ok) throw Exception('No app could open the Play Store link');
    } catch (e) {
      ErrorReporter.report(e,
          where: 'Rate Billket', message: 'Could not open Google Play. Search "Billket" in the Play Store.', show: true);
    }
  }
}
