import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/session.dart';
import '../../core/staff_permissions.dart';
import '../../core/subscription_service.dart';
import '../../data/repositories.dart' show PlanQuotaExceeded;
import '../../theme/stitch_theme.dart';
import 'upgrade_paywall_sheet.dart';

/// Shown instead of a paid screen when the business's plan does not include it.
///
/// The check sits inside each paid screen (not only on the buttons that open
/// it), so no shortcut anywhere in the app can bypass the plan.
class PlanLockedScreen extends StatelessWidget {
  const PlanLockedScreen({
    super.key,
    required this.featureName,
    required this.description,
    this.requiredTier = SubscriptionTier.silver,
  });

  final String featureName;
  final String description;
  final SubscriptionTier requiredTier;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(featureName)),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: StitchColors.primary.withValues(alpha: 0.10),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.lock_rounded, size: 34, color: StitchColors.primary),
              ),
              const SizedBox(height: 18),
              Text(
                '$featureName needs the ${requiredTier.displayName} plan',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                description,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: StitchColors.textSecondary, height: 1.4),
              ),
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: () => UpgradePaywallSheet.show(
                  context,
                  featureName: featureName,
                  description: description,
                  requiredTier: requiredTier,
                ),
                icon: const Icon(Icons.workspace_premium_rounded),
                label: const Text('See plans'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// For actions that open a sheet or dialog: shows the upgrade sheet and
/// returns false when the plan does not include the feature.
bool checkPlanOrShowPaywall(
  BuildContext context, {
  required bool allowed,
  required String featureName,
  required String description,
  SubscriptionTier requiredTier = SubscriptionTier.silver,
}) {
  if (allowed) return true;
  UpgradePaywallSheet.show(
    context,
    featureName: featureName,
    description: description,
    requiredTier: requiredTier,
  );
  return false;
}

/// Redraws a paid screen when the plan changes, so buying a plan from the
/// lock screen unlocks it right away.
mixin RebuildOnPlanChange<T extends StatefulWidget> on State<T> {
  void _onPlanChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    SubscriptionService.instance.addListener(_onPlanChanged);
  }

  @override
  void dispose() {
    SubscriptionService.instance.removeListener(_onPlanChanged);
    super.dispose();
  }
}

/// Shown on a computer or in a browser when the plan is Free, Starter or Silver:
/// those plans use Billket on the phone only.
class DesktopPlanLockedScreen extends StatelessWidget {
  const DesktopPlanLockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final tier = SubscriptionService.instance.currentTier;
    return Scaffold(
      backgroundColor: StitchColors.surface,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
                side: const BorderSide(color: StitchColors.outline),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [StitchColors.primary, Color(0xFF4F46E5)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    child: const Icon(Icons.desktop_access_disabled_rounded, color: Colors.white, size: 52),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 22, 24, 8),
                    child: Column(
                      children: [
                        const Text(
                          'Billket on computer needs the Gold plan',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Your business is on the ${tier.displayName} plan, which works in the Billket phone app. '
                          'Upgrade to Gold or higher to use Billket on a computer or in a browser. '
                          'Your data is safe and stays the same on your phone.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 14, height: 1.45, color: StitchColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: StitchColors.primary,
                            minimumSize: const Size.fromHeight(48),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                          onPressed: () => UpgradePaywallSheet.show(
                            context,
                            featureName: 'Billket on computer',
                            description: 'Use Billket in a web browser on your computer.',
                            requiredTier: SubscriptionTier.gold,
                          ),
                          icon: const Icon(Icons.workspace_premium_rounded),
                          label: const Text('See plans', style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(46),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                          onPressed: () => context.read<Session>().logout(),
                          icon: const Icon(Icons.logout_rounded),
                          label: const Text('Sign out'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// If [error] is a used-up plan limit, shows the "quota over" popup and
/// returns true; otherwise returns false so the caller shows its own error.
bool showIfQuotaError(BuildContext context, Object error) {
  if (error is StaffPermissionDenied) {
    if (context.mounted) showNoPermission(context, error.permission);
    return true;
  }
  if (error is! PlanQuotaExceeded) return false;
  if (context.mounted) {
    showDialog<void>(context: context, builder: (_) => QuotaReachedDialog(quota: error));
  }
  return true;
}

/// "Plan limit reached" popup, in the app's style.
class QuotaReachedDialog extends StatelessWidget {
  const QuotaReachedDialog({super.key, required this.quota});

  final PlanQuotaExceeded quota;

  IconData get _icon => switch (quota.kind) {
        'invoice' => Icons.receipt_long_rounded,
        'purchase' => Icons.shopping_cart_rounded,
        'customer' || 'supplier' => Icons.people_alt_rounded,
        'item' => Icons.inventory_2_rounded,
        'staff' => Icons.badge_rounded,
        _ => Icons.lock_rounded,
      };

  String get _title => switch (quota.kind) {
        'invoice' => 'Sales bill limit reached',
        'purchase' => 'Purchase bill limit reached',
        'customer' => 'Customer limit reached',
        'supplier' => 'Supplier limit reached',
        'item' => 'Item limit reached',
        'staff' => 'Staff limit reached',
        _ => 'Plan limit reached',
      };

  @override
  Widget build(BuildContext context) {
    final plan = SubscriptionService.instance.currentTier.displayName;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: Column(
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
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), shape: BoxShape.circle),
                  child: Icon(_icon, color: Colors.white, size: 32),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${quota.used} / ${quota.limit} used',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 4),
            child: Column(
              children: [
                Text(
                  _title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                ),
                const SizedBox(height: 8),
                Text(
                  'Your $plan plan includes ${quota.limit} ${quota.label}, and all of them are used. '
                  'Upgrade your plan to keep going. Everything you have already saved stays as it is.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13.5, height: 1.45, color: StitchColors.textSecondary),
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
                        featureName: _title,
                        description: 'Upgrade for more ${quota.label}.',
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
      ),
    );
  }
}

/// For buttons and menu items: true when the signed-in person may do
/// [permission]; otherwise shows why not and returns false.
bool checkStaffPermission(BuildContext context, StaffPermission permission) {
  if (context.read<Session>().has(permission)) return true;
  showNoPermission(context, permission);
  return false;
}

/// "Not allowed for your role" popup.
Future<void> showNoPermission(BuildContext context, StaffPermission permission) {
  final session = context.read<Session>();
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(vertical: 22),
            color: const Color(0xFFFFF7ED),
            child: const Icon(Icons.lock_person_rounded, color: Color(0xFFEA580C), size: 46),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 6),
            child: Column(
              children: [
                Text(
                  'Not allowed for ${session.roleDisplayName}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                ),
                const SizedBox(height: 8),
                Text(
                  '"${permission.label}" is switched off for your role. '
                  'Ask the business owner to allow it in More → Staff Management.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13.5, height: 1.45, color: StitchColors.textSecondary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: StitchColors.primary,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      )),
    ),
  );
}
