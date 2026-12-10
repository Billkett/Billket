import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/subscription/upgrade_paywall_sheet.dart';
import '../theme/stitch_theme.dart';
import 'subscription_service.dart';

/// Thrown by a lookup when the server says the Free plan's GST lookups are used up.
class GstLookupLimitException implements Exception {
  const GstLookupLimitException({this.used, this.limit});
  final int? used;
  final int? limit;
  @override
  String toString() => 'GST lookup limit reached';
}

/// Counts the different GST numbers a business has fetched. On the Free plan
/// the first [kFreeGstLookupLimit] are allowed; fetching one of those again is
/// always fine. The server keeps the same count, so reinstalling or using a
/// second phone does not reset it.
class GstLookupQuota {
  GstLookupQuota._();

  static String _key(int businessId) => 'gst_lookups.$businessId';

  static Future<List<String>> fetched(int businessId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_key(businessId)) ?? const [];
  }

  /// True when this GSTIN may be fetched now.
  static Future<bool> allows(int businessId, String gstin, {int? limit}) async {
    final max = limit ?? SubscriptionService.instance.gstLookupLimit;
    if (max < 0) return true;
    final done = await fetched(businessId);
    return done.contains(gstin.toUpperCase()) || done.length < max;
  }

  static Future<void> record(int businessId, String gstin) async {
    final prefs = await SharedPreferences.getInstance();
    final done = [...?prefs.getStringList(_key(businessId))];
    final g = gstin.toUpperCase();
    if (!done.contains(g)) {
      done.add(g);
      await prefs.setStringList(_key(businessId), done);
    }
  }

  /// Lookups left on the Free plan (null = unlimited).
  static Future<int?> remaining(int businessId) async {
    final max = SubscriptionService.instance.gstLookupLimit;
    if (max < 0) return null;
    final used = (await fetched(businessId)).length;
    return (max - used).clamp(0, max);
  }

  static Future<void> showLimitReached(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => const GstLimitDialog(),
    );
  }
}

/// "Free GST lookups used up" popup, in the app's style.
class GstLimitDialog extends StatelessWidget {
  const GstLimitDialog({super.key});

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
            padding: const EdgeInsets.symmetric(vertical: 24),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [StitchColors.primary, Color(0xFF4F46E5)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Column(
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.manage_search_rounded, color: Colors.white, size: 34),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    '$kFreeGstLookupLimit / $kFreeGstLookupLimit used',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(22, 18, 22, 4),
            child: Column(
              children: [
                Text(
                  'Free GST lookups used up',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                ),
                SizedBox(height: 8),
                Text(
                  'The Free plan includes $kFreeGstLookupLimit GST number lookups. Upgrade to fetch party '
                  'name and address from any GST number automatically. You can still type the details yourself.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, height: 1.45, color: StitchColors.textSecondary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Not now'),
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
                    onPressed: () {
                      final nav = Navigator.of(context);
                      final ctx = nav.context;
                      nav.pop();
                      UpgradePaywallSheet.show(
                        ctx,
                        featureName: 'Unlimited GST lookups',
                        description: 'Fetch party name, address and state from any GST number.',
                        requiredTier: SubscriptionTier.starter,
                      );
                    },
                    child: const Text('Upgrade', style: TextStyle(fontWeight: FontWeight.w700)),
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
