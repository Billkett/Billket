import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/api_client.dart';
import '../../core/dates.dart';
import '../../core/session.dart';
import '../../core/subscription_service.dart';
import '../../core/razorpay_service.dart';
import '../../data/repositories.dart';
import '../../sync/sync_engine.dart';
import '../../utils/widgets.dart';

/// One paid plan as shown on the page.
class _PlanInfo {
  const _PlanInfo({
    required this.tier,
    required this.short,
    required this.title,
    required this.description,
    required this.highlights,
    required this.color,
    this.badge,
  });
  final SubscriptionTier tier;
  final String short;
  final String title;
  /// Yearly price before GST, from the same table the checkout uses.
  int get price => tier.annualPriceInInr;
  final String description;
  final List<String> highlights;
  final Color color;
  final String? badge;
}

const _plans = <_PlanInfo>[
  _PlanInfo(
    tier: SubscriptionTier.starter,
    short: 'Starter',
    title: 'Starter',
    color: Color(0xFF0EA5E9),
    description: 'For small shops and traders who need unlimited billing.',
    highlights: [
      'Unlimited sales & purchase bills',
      'Sales & purchase returns, quotations',
      '500 customers, 500 suppliers, 1,000 items',
      'Basic profit & loss, Excel export, cloud backups',
      '500 WhatsApp bills a month',
    ],
  ),
  _PlanInfo(
    tier: SubscriptionTier.silver,
    short: 'Silver',
    title: 'Silver',
    color: Color(0xFF2563EB),
    badge: 'Most popular',
    description: 'For growing businesses with staff, orders and GST e-invoicing.',
    highlights: [
      'Everything in Starter',
      'Sales & purchase orders, delivery challans',
      'Barcode scanning & low stock alerts',
      'E-invoice (IRN) & 10 e-way bills a month',
      'Bank accounts & Tally export',
      '2 businesses, 2 users, unlimited WhatsApp bills',
    ],
  ),
  _PlanInfo(
    tier: SubscriptionTier.gold,
    short: 'Gold',
    title: 'Gold',
    color: Color(0xFFD97706),
    badge: 'Best value',
    description: 'Full accounting and more users, on phone and web.',
    highlights: [
      'Everything in Silver',
      '10,000 customers & 25,000 items',
      'Unlimited e-way bills & restores',
      'Balance sheet & party-wise profit',
      '5 businesses & 5 staff users',
      'Priority support',
    ],
  ),
  _PlanInfo(
    tier: SubscriptionTier.businessPro,
    short: 'Pro',
    title: 'Business Pro',
    color: Color(0xFF7C3AED),
    badge: 'Unlimited',
    description: 'No limits on customers, items, businesses or staff.',
    highlights: [
      'Everything in Gold, with no limits',
      'Up to 10 businesses in one account',
      'Unlimited staff users & devices',
      'Advanced profit analytics & a dedicated manager',
    ],
  ),
];

class SubscriptionPlansScreen extends StatefulWidget {
  const SubscriptionPlansScreen({super.key});

  @override
  State<SubscriptionPlansScreen> createState() => _SubscriptionPlansScreenState();
}

class _SubscriptionPlansScreenState extends State<SubscriptionPlansScreen> {
  bool _loading = false;
  SubscriptionTier? _selected;

  /// The plan shown first: the next plan up from yours, Silver when you are
  /// on Free, or your own plan when it is the top one or has run out.
  SubscriptionTier _defaultTier() {
    final sub = SubscriptionService.instance;
    final current = sub.currentTier;
    if (current == SubscriptionTier.free) return SubscriptionTier.silver;
    if (sub.isExpired) return current;
    final i = _plans.indexWhere((p) => p.tier == current);
    return i >= 0 && i < _plans.length - 1 ? _plans[i + 1].tier : current;
  }

  @override
  void initState() {
    super.initState();
    _refreshCurrentSubscription();
  }

  Future<void> _refreshCurrentSubscription() async {
    final session = context.read<Session>();
    if (session.cloudBusinessId != null && session.token != null) {
      await SubscriptionService.instance.syncWithServer(
        cloudBusinessId: session.cloudBusinessId!,
        token: session.token!,
        localBusinessId: session.businessId,
        phone: session.phone,
        email: session.email,
      );
      if (mounted) setState(() {});
    }
  }

  Future<Map<String, dynamic>?> _fetchQuote(String cloudBizId, SubscriptionTier tier, String token) async {
    try {
      final client = ApiClient()..setToken(token);
      final res = await client
          .get('/api/v1/subscription/quote?tier=${tier.name == 'businessPro' ? 'business_pro' : tier.name}&businessId=$cloudBizId')
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      return body is Map<String, dynamic> ? body : null;
    } catch (_) {
      return null;
    }
  }

  static String _rupees(num? v) {
    final n = (v ?? 0).toDouble();
    return n == n.roundToDouble() ? '₹${n.toStringAsFixed(0)}' : '₹${n.toStringAsFixed(2)}';
  }

  Future<bool?> _confirmAmount(SubscriptionTier tier, Map<String, dynamic> q) {
    final credit = (q['creditInInr'] as num?) ?? 0;
    final gstRate = (q['gstRatePercent'] as num?) ?? 18;
    Widget line(String label, String value, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w500)),
              Text(value, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
            ],
          ),
        );
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('${tier.displayName} plan — 1 year'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            line('Plan price', _rupees(q['targetPriceInInr'] as num?)),
            if (credit > 0) line('Credit for your current plan', '− ${_rupees(credit)}'),
            line('Taxable amount', _rupees(q['baseInInr'] as num?)),
            line('GST @ $gstRate%', _rupees(q['gstInInr'] as num?)),
            const Divider(),
            line('Total to pay', _rupees(q['netPayableInInr'] as num?), bold: true),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Pay ${_rupees(q['netPayableInInr'] as num?)}')),
        ],
      ),
    );
  }

  Future<void> _handleUpgrade(SubscriptionTier tier) async {
    if (tier == SubscriptionTier.free) return;

    final session = context.read<Session>();
    final subService = SubscriptionService.instance;

    if (tier == subService.currentTier && !subService.isExpired) {
      showAppMessage(context, 'You are already subscribed to ${tier.displayName}.');
      return;
    }

    setState(() => _loading = true);

    try {
      final business = session.businessId != null
          ? await Repository.instance.getBusiness(session.businessId!)
          : null;

      // This business's own cloud business, so the plan is bought for the
      // right business when the account has several.
      final ownCloudId = session.businessId == null
          ? null
          : (await Repository.instance.cloudBusinessIdFor(session.businessId!) ??
              await SyncEngine.instance.cloudBusinessFor(session.businessId!));
      final cloudBizId = ownCloudId ??
          session.cloudBusinessId ??
          (session.businessId != null ? 'local_${session.businessId}' : 'biz_default');

      // The exact amount (credit for the current plan + 18% GST) comes from
      // the server and is shown before paying.
      if (ownCloudId != null && session.token != null && session.token!.isNotEmpty) {
        final quote = await _fetchQuote(ownCloudId, tier, session.token!);
        if (!mounted) return;
        if (quote != null) {
          final ok = await _confirmAmount(tier, quote);
          if (ok != true) {
            if (mounted) setState(() => _loading = false);
            return;
          }
        }
      }

      final result = await RazorpayService.instance.checkout(
        tier: tier,
        cloudBusinessId: cloudBizId,
        businessName: business?.name ?? 'PricePilot Business',
        localBusinessId: session.businessId,
        email: business?.email ?? session.cloudEmail,
        phone: business?.phone ?? session.mobile,
        token: session.token,
      );

      if (mounted) {
        setState(() => _loading = false);

        if (result.success) {
          showDialog(
            context: context,
            builder: (_) => AlertDialog(
        scrollable: true,
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.check_circle_rounded, color: Color(0xFF059669), size: 28),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Upgrade Activated!',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
                    ),
                  ),
                ],
              ),
              content: Text(
                'Congratulations! Your business is now activated on the ${tier.displayName} plan for 1 year.\n\nAll premium features, higher limits, and capabilities are unlocked immediately.',
                style: const TextStyle(fontSize: 14, height: 1.5, color: Color(0xFF334155)),
              ),
              actions: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () {
                    Navigator.of(context).pop();
                    setState(() {});
                  },
                  child: const Text('Awesome'),
                ),
              ],
            ),
          );
        } else {
          showAppMessage(context, result.message ?? 'Payment cancelled or verification failed.', error: true);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showAppMessage(context, 'Payment initiation failed: $e', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final subService = SubscriptionService.instance;
    final currentTier = subService.currentTier;
    final selTier = _selected ?? _defaultTier();
    final selected = _plans.firstWhere((p) => p.tier == selTier, orElse: () => _plans[1]);

    return Scaffold(
      bottomNavigationBar: _buildBottomBar(selected),
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Plans & billing'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh Status',
            onPressed: _refreshCurrentSubscription,
          ),
        ],
      ),
      body: Stack(
        children: [
          ListView(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 24 + MediaQuery.paddingOf(context).bottom),
            children: [
              // Active Plan Status Header Card
              _buildCurrentStatusCard(subService),
              const SizedBox(height: 24),

              const Text(
                'Choose a plan',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
              ),
              const SizedBox(height: 4),
              Text(
                'Billed yearly. Your plan starts as soon as you pay.',
                style: TextStyle(fontSize: 13, height: 1.4, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 14),
              _buildTierSelector(selected, currentTier),
              const SizedBox(height: 12),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: _buildPlanDetail(selected, key: ValueKey(selected.tier)),
              ),
              const SizedBox(height: 16),

              _buildFreePlanCard(isCurrent: currentTier == SubscriptionTier.free),
              const SizedBox(height: 24),

              // Expandable Deep Comparison Matrix
              _buildComparisonSection(),
              const SizedBox(height: 16),

              // Trust & Security Notice
              _buildSecurityFooter(),
            ],
          ),

          if (_loading)
            Container(
              color: Colors.black.withValues(alpha: 0.4),
              child: const Center(
                child: Card(
                  elevation: 8,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(strokeWidth: 3),
                        SizedBox(height: 16),
                        Text(
                          'Connecting to Razorpay...',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCurrentStatusCard(SubscriptionService subService) {
    final tier = subService.currentTier;
    final isFree = tier == SubscriptionTier.free;
    final isExpired = subService.isExpired;
    final days = subService.daysRemaining;
    final expires = subService.expiresAt;
    // Share of the yearly cycle still left, for the bar.
    final left = isFree || isExpired ? 0.0 : (days / 365).clamp(0.0, 1.0);
    final statusColor = isExpired
        ? const Color(0xFFF87171)
        : (isFree ? const Color(0xFFCBD5E1) : const Color(0xFF34D399));
    final statusText = isExpired ? 'Expired' : (isFree ? 'Free' : 'Active');

    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1E3A8A), Color(0xFF3949AB)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(
              'YOUR PLAN',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.7),
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 7, height: 7, decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Text(statusText,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
              ]),
            ),
          ]),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tier.displayName,
                      style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isFree
                          ? '10 bills and basic stock included'
                          : isExpired
                              ? 'Renew to get your paid features back'
                              : (expires != null
                                  ? 'Renews on ${displayDate(isoDate(expires))}'
                                  : 'Yearly plan'),
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 13),
                    ),
                  ],
                ),
              ),
              if (!isFree && !isExpired)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('$days',
                        style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800, height: 1)),
                    const SizedBox(height: 4),
                    Text(days == 1 ? 'day left' : 'days left',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 12)),
                  ],
                ),
            ],
          ),
          if (!isFree && !isExpired) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: left,
                minHeight: 6,
                backgroundColor: Colors.white.withValues(alpha: 0.18),
                valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// What the main button does for [plan], given the plan you have now.
  ({String label, bool enabled, bool upgrade}) _actionFor(_PlanInfo plan) {
    final sub = SubscriptionService.instance;
    final current = sub.currentTier;
    final onPaid = current != SubscriptionTier.free && !sub.isExpired;
    final isCurrent = plan.tier == current;
    if (isCurrent && !sub.isExpired) return (label: 'Your current plan', enabled: false, upgrade: false);
    if (isCurrent) return (label: 'Renew ${plan.title}', enabled: true, upgrade: false);
    if (onPaid && plan.tier.annualPriceInInr <= current.annualPriceInInr) {
      return (label: 'Included in ${current.displayName}', enabled: false, upgrade: false);
    }
    return (label: onPaid ? 'Upgrade to ${plan.title}' : 'Get ${plan.title}', enabled: true, upgrade: onPaid);
  }

  static String _inr(int v) {
    final s = v.toString();
    if (s.length <= 3) return '₹$s';
    return '₹${s.substring(0, s.length - 3)},${s.substring(s.length - 3)}';
  }

  Widget _buildTierSelector(_PlanInfo selected, SubscriptionTier currentTier) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFEEF2F7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          for (final p in _plans)
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _selected = p.tier),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
                  decoration: BoxDecoration(
                    color: p.tier == selected.tier ? Colors.white : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: p.tier == selected.tier
                        ? [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 8, offset: const Offset(0, 2))]
                        : null,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (p.tier == currentTier) ...[
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(color: Color(0xFF059669), shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(
                            p.short,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: p.tier == selected.tier ? p.color : const Color(0xFF475569),
                            ),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _inr(p.price),
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF64748B)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlanDetail(_PlanInfo plan, {Key? key}) {
    final sub = SubscriptionService.instance;
    final isCurrent = plan.tier == sub.currentTier;
    final action = _actionFor(plan);
    final perMonth = (plan.price / 12).round();

    return Container(
      key: key,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: plan.color.withValues(alpha: 0.35), width: 1.4),
        boxShadow: [BoxShadow(color: plan.color.withValues(alpha: 0.08), blurRadius: 18, offset: const Offset(0, 6))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Coloured header: name, badge, price.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            color: plan.color.withValues(alpha: 0.07),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: plan.color, borderRadius: BorderRadius.circular(10)),
                    child: const Icon(Icons.workspace_premium_rounded, color: Colors.white, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(plan.title,
                        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Color(0xFF0F172A))),
                  ),
                  if (isCurrent || plan.badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: isCurrent ? const Color(0xFF059669) : plan.color,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        isCurrent ? 'Current plan' : plan.badge!,
                        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800),
                      ),
                    ),
                ]),
                const SizedBox(height: 12),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.end,
                  spacing: 6,
                  children: [
                    Text(_inr(plan.price),
                        style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, color: Color(0xFF0F172A), height: 1.05)),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('/ year + GST',
                          style: TextStyle(fontSize: 13, color: Colors.grey.shade600, fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text('About ${_inr(perMonth)} a month',
                    style: TextStyle(fontSize: 12.5, color: plan.color, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(plan.description,
                    style: const TextStyle(fontSize: 13.5, height: 1.4, color: Color(0xFF334155), fontWeight: FontWeight.w500)),
                const SizedBox(height: 12),
                for (final h in plan.highlights)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(color: plan.color.withValues(alpha: 0.12), shape: BoxShape.circle),
                          child: Icon(Icons.check_rounded, size: 14, color: plan.color),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(h, style: const TextStyle(fontSize: 13.5, height: 1.35, color: Color(0xFF1E293B))),
                        ),
                      ],
                    ),
                  ),
                if (action.upgrade) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: const Color(0xFFECFDF5), borderRadius: BorderRadius.circular(10)),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.savings_outlined, size: 18, color: Color(0xFF047857)),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'What you paid for your current plan is taken off the price. The new plan runs for 1 year from today.',
                            style: TextStyle(fontSize: 12, height: 1.35, fontWeight: FontWeight.w600, color: Color(0xFF047857)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Fixed at the bottom: the selected plan's price and its button.
  Widget _buildBottomBar(_PlanInfo plan) {
    final action = _actionFor(plan);
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: const Border(top: BorderSide(color: Color(0xFFE2E8F0))),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 12, offset: const Offset(0, -4))],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(plan.title,
                      style: const TextStyle(fontSize: 12, color: Color(0xFF64748B), fontWeight: FontWeight.w600)),
                  Text('${_inr(plan.price)}/yr',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Color(0xFF0F172A))),
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: plan.color,
                    disabledBackgroundColor: const Color(0xFFF1F5F9),
                    disabledForegroundColor: const Color(0xFF64748B),
                    minimumSize: const Size.fromHeight(50),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: action.enabled ? () => _handleUpgrade(plan.tier) : null,
                  child: Text(action.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFreePlanCard({bool isCurrent = false}) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isCurrent ? const Color(0xFF059669) : Colors.grey.shade200,
          width: isCurrent ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Free plan',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF0F172A),
                ),
              ),
              if (isCurrent)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'ACTIVE',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF334155),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            '₹0 forever · 10 bills · 50 customers · basic stock',
            style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
          ),
        ],
      ),
    );
  }

  Widget _buildComparisonSection() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.grey.shade200),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        title: const Text(
          'Compare all plans',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Color(0xFF0F172A),
          ),
        ),
        subtitle: const Text(
          'Limits and features of every plan, side by side',
          style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
        ),
        childrenPadding: const EdgeInsets.all(16),
        children: [
          _buildComparisonTable(),
        ],
      ),
    );
  }

  Widget _buildComparisonTable() {
    final rows = [
      ['Sales Invoices', '10', 'Unlimited', 'Unlimited', 'Unlimited', 'Unlimited'],
      ['Purchases', '10', 'Unlimited', 'Unlimited', 'Unlimited', 'Unlimited'],
      ['Returns & Quotes', '❌', '✅', '✅', '✅', '✅'],
      ['Sales / PO / Challan', '❌', '❌', '✅', '✅', '✅'],
      ['Customer Limit', '50', '500', '2,500', '10,000', 'Unlimited'],
      ['Item Catalog', '100', '1,000', '5,000', '25,000', 'Unlimited'],
      ['Stock Management', 'Basic', 'Basic', 'Advanced', 'Advanced', 'Advanced'],
      ['Barcode & Low Stock', '❌', '❌', '✅', '✅', '✅'],
      ['Govt E-Invoice IRN', '❌', '❌', '✅', '✅', '✅'],
      ['E-Way Bill Generation', '❌', '❌', '10/month', 'Unlimited', 'Unlimited'],
      ['Bank Management Hub', '❌', '❌', '✅', '✅', '✅'],
      ['Tally XML Export', '❌', '❌', '✅', '✅', '✅'],
      ['P&L Financials', '❌', 'Basic', 'Basic', 'Advanced', 'Advanced'],
      ['Balance Sheet / Acct', '❌', '❌', '❌', '✅', '✅'],
      ['Web app (browser)', '❌', '❌', '✅', '✅', '✅'],
      ['Companies Allowed', '1', '1', '2', '5', '10'],
      ['Staff Users', '1', '1', '2', '5', 'Unlimited'],
      ['Cloud backup files', '❌', '✅', '✅', '✅', '✅'],
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowColor: WidgetStateProperty.all(const Color(0xFFF1F5F9)),
        columnSpacing: 16,
        columns: const [
          DataColumn(label: Text('Feature', style: TextStyle(fontWeight: FontWeight.bold))),
          DataColumn(label: Text('Free', style: TextStyle(fontWeight: FontWeight.bold))),
          DataColumn(label: Text('Starter', style: TextStyle(fontWeight: FontWeight.bold))),
          DataColumn(label: Text('Silver', style: TextStyle(fontWeight: FontWeight.bold))),
          DataColumn(label: Text('Gold', style: TextStyle(fontWeight: FontWeight.bold))),
          DataColumn(label: Text('Pro', style: TextStyle(fontWeight: FontWeight.bold))),
        ],
        rows: rows.map((r) {
          return DataRow(
            cells: [
              DataCell(Text(r[0], style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12))),
              DataCell(Text(r[1], style: const TextStyle(fontSize: 12))),
              DataCell(Text(r[2], style: const TextStyle(fontSize: 12))),
              DataCell(Text(r[3], style: const TextStyle(fontSize: 12))),
              DataCell(Text(r[4], style: const TextStyle(fontSize: 12))),
              DataCell(Text(r[5], style: const TextStyle(fontSize: 12))),
            ],
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSecurityFooter() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_outline_rounded, color: Color(0xFF1E3A8A), size: 24),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Secure payment by Razorpay',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Pay by UPI, card or net banking. Billket never sees your card or bank details.',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.grey.shade600,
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
