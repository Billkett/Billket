import 'dart:async';
import '../../core/app_update_checker.dart';
import '../../core/reminder_notifications.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/money.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../sync/sync_engine.dart';
import '../../sync/other_devices_banner.dart';
import '../../sync/sync_progress_screen.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../customers/customer_form.dart';
import '../expenses/expense_form.dart';
import '../inventory/product_form.dart';
import '../payments/payment_form.dart';
import '../purchases/purchase_builder_screen.dart';
import '../purchases/purchase_order_builder_screen.dart';
import '../sales/delivery_challan_builder_screen.dart';
import '../sales/invoice_builder_screen.dart';
import '../orders/orders_screen.dart';
import '../sales/quotation_builder_screen.dart';
import '../sales/quotation_detail_screen.dart';
import '../sales/sales_order_builder_screen.dart';
import '../returns/note_builder_screen.dart';
import '../../core/subscription_service.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../sales/delivery_challan_detail_screen.dart';
import '../sales/invoice_detail_screen.dart';
import '../sales/invoice_list_tab.dart';
import '../purchases/purchase_detail_screen.dart';
import '../suppliers/supplier_form.dart';
import '../search/search_screen.dart';
import '../reports/reports_menu_screen.dart';
import '../banking/cash_bank_hub_screen.dart';
import '../gst/gst_center_screen.dart';
import '../shell/business_switcher_sheet.dart';
import '../../core/dates.dart';
import '../../core/due_alerts.dart';
import '../../l10n/app_localizations.dart';
import '../../finance/stock_moves_screen.dart';
import 'payables_screen.dart';
import 'receivables_screen.dart';
import '../../core/restock_notification_service.dart';
import '../inventory/restock_price_update_sheet.dart';
import '../../core/error_reporter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/in_app_notice.dart';
import '../../core/rate_prompt.dart';

/// Number of alert groups shown on Home's bell (low stock, out of stock,
/// overdue, near expiry, restock review). The bell on the other tabs shows the
/// same number.
final ValueNotifier<int> homeAlertCount = ValueNotifier<int>(0);

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.onSwitchTab, this.onDataChanged});

  /// Opens Home's alerts sheet (set while Home is alive).
  static VoidCallback? openAlerts;
  final ValueChanged<int>? onSwitchTab;
  final VoidCallback? onDataChanged;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final FabVisibility _fab = FabVisibility();
  // The greeting ("Good morning" ...) and the date are worked out when Home
  // is drawn. Home can stay open all day, so redraw it when the app comes
  // back to the screen and whenever the part of the day or the date changes.
  AppLifecycleListener? _lifecycle;
  Timer? _clock;
  String _dayPart = _currentDayPart();

  static String _currentDayPart() {
    final now = DateTime.now();
    final part = now.hour >= 4 && now.hour < 12 ? 'm' : (now.hour >= 12 && now.hour < 17 ? 'a' : 'e');
    return '${now.year}-${now.month}-${now.day}-$part';
  }

  void _refreshDayPart() {
    final part = _currentDayPart();
    if (part != _dayPart && mounted) setState(() => _dayPart = part);
  }
  Map<String, int>? totals;
  List<TransactionRecord>? recent;
  Business? business;
  List<double> salesHistory = [];
  List<double> profitHistory = [];
  int low = 0;
  int out = 0;
  int belowZero = 0;
  int overdueCount = 0;
  int overdueAmount = 0;
  int nearExpiryCount = 0;
  int pendingRestockCount = 0;
  ReceivablesSummary? receivables;
  PayablesSummary? payables;
  String snapshotTimeframe = 'Today';
  DateTimeRange? customDateRange;
  TrendInfo salesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%');
  TrendInfo purchasesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%');
  TrendInfo expensesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%');
  TrendInfo revenueTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%');
  TrendInfo profitTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%');
  String comparisonLabel = 'vs yesterday';

  Future<void> _load() async {
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    final repo = Repository.instance;
    final results = await Future.wait([
      repo.dashboardPerformance(
        businessId,
        snapshotTimeframe,
        customStart: customDateRange?.start,
        customEnd: customDateRange?.end,
      ),
      repo.recentTransactions(businessId, limit: 5),
      repo.getBusiness(businessId),
      repo.lowStockCount(businessId),
      repo.outOfStockCount(businessId),
      repo.overdueInvoicesSummary(businessId),
      repo.receivablesSummary(businessId),
      repo.payablesSummary(businessId),
      repo.nearExpiryProductsCount(businessId),
      RestockNotificationService.instance.getPendingCount(businessId),
      repo.negativeStockCount(businessId),
    ]);

    final perf = results[0] as DashboardPerformance;
    final recents = results[1] as List<TransactionRecord>;
    final biz = results[2] as Business?;
    final lowCount = results[3] as int;
    final outCount = results[4] as int;
    final overdueSummary = results[5] as (int, int);
    final recSummary = results[6] as ReceivablesSummary;
    final paySummary = results[7] as PayablesSummary;
    final nearExpCount = results[8] as int;
    final pendingRestocks = results[9] as int;
    final negativeCount = results[10] as int;

    await SyncEngine.instance.refreshPending();
    if (!mounted) return;
    setState(() {
      totals = perf.totals;
      salesTrend = perf.salesTrend;
      purchasesTrend = perf.purchasesTrend;
      expensesTrend = perf.expensesTrend;
      revenueTrend = perf.revenueTrend;
      profitTrend = perf.profitTrend;
      comparisonLabel = perf.comparisonLabel;
      salesHistory = perf.salesHistory;
      profitHistory = perf.profitHistory;
      recent = recents;
      business = biz;
      low = lowCount;
      out = outCount;
      belowZero = negativeCount;
      overdueCount = overdueSummary.$1;
      overdueAmount = overdueSummary.$2;
      nearExpiryCount = nearExpCount;
      pendingRestockCount = pendingRestocks;
      homeAlertCount.value = (lowCount > 0 ? 1 : 0) +
          (outCount > 0 ? 1 : 0) +
          (overdueSummary.$1 > 0 ? 1 : 0) +
          (nearExpCount > 0 ? 1 : 0) +
          (pendingRestocks > 0 ? 1 : 0);
      receivables = recSummary;
      payables = paySummary;
    });
    _checkAndShowProactiveAlerts();
  }

  bool _alertShownThisSession = false;

  static int _lastAlertTotal(String fingerprint) =>
      fingerprint.split('|').skip(1).map((p) => int.tryParse(p) ?? 0).fold(0, (a, b) => a + b);

  bool _dueCheckRunning = false;

  void _checkAndShowProactiveAlerts() {
    if (!mounted) return;
    // Reminder popup + phone reminders: checked on every refresh, so an edited
    // expiry date or a newly due bill shows up straight away. The popup itself
    // only re-appears when its contents change (or on a new day).
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _dueCheckRunning) return;
      _dueCheckRunning = true;
      try {
        ReminderNotifications.instance.requestPermission();
        final bizId = context.read<Session>().businessId;
        if (bizId != null) {
          await showDueAlertsIfNeeded(context, bizId, outOfStock: out, onOpenStock: _showOutOfStockSheet);
        }
        if (mounted) await ReminderNotifications.instance.askToRingOnTime(context);
        // New version on Google Play? (asks once per app run)
        if (mounted) await AppUpdateChecker.checkAndPrompt(context);
        // After 20 bills, a polite one-time request for a Play Store rating.
        if (mounted) await RatePrompt.maybeAsk(context);
      } finally {
        _dueCheckRunning = false;
      }
    });

    if (_alertShownThisSession) return;
    _alertShownThisSession = true;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        // Once a day per business (again only if the numbers change), never on
        // top of the daily reminder banner: it used to come back every time
        // the Home screen opened.
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted || InAppNotice.isShowing) return;
        final bizId = context.read<Session>().businessId;
        if (bizId == null) return;
        final prefs = await SharedPreferences.getInstance();
        final now = DateTime.now();
        final today = '${now.year}-${now.month}-${now.day}';
        final fingerprint = '$today|$nearExpiryCount|$low|$pendingRestockCount';
        final key = 'home_stock_alert.last.$bizId';
        if (prefs.getString(key) == fingerprint ||
            (prefs.getString(key)?.startsWith('$today|') ?? false) &&
                nearExpiryCount + low + pendingRestockCount <= _lastAlertTotal(prefs.getString(key)!)) {
          return;
        }
        if (nearExpiryCount + low + pendingRestockCount == 0) return;
        await prefs.setString(key, fingerprint);
        if (!mounted) return;
        if (nearExpiryCount > 0) {
          showAppMessage(
            context,
            '$nearExpiryCount ${nearExpiryCount == 1 ? "product is" : "products are"} expiring soon. Tap to review batches.',
            title: 'Near Expiry Alert',
            warning: true,
            icon: Icons.event_busy_rounded,
            onTap: _showNearExpirySheet,
          );
        } else if (low > 0) {
          showAppMessage(
            context,
            '$low ${low == 1 ? "item has" : "items have"} reached minimum reorder level.',
            title: 'Low Stock Alert',
            warning: true,
            icon: Icons.warning_amber_rounded,
            onTap: _showLowStockSheet,
          );
        } else if (pendingRestockCount > 0) {
          showAppMessage(
            context,
            '$pendingRestockCount newly received restocked ${pendingRestockCount == 1 ? "item needs" : "items need"} price and expiry review.',
            title: 'Restock Review Pending',
            warning: true,
            icon: Icons.price_change_outlined,
            onTap: () async {
              final session = context.read<Session>();
              final bizId = session.businessId;
              if (bizId != null) {
                await RestockPriceUpdateSheet.showPending(context, businessId: bizId);
                await _load();
              }
            },
          );
        }
      } catch (e) {
        ErrorReporter.report(e, where: 'Home: stock/expiry alerts');
      }
    });
  }

  Future<void> _loadTotalsForTimeframe(String tf) async {
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    final repo = Repository.instance;

    DateTime? cStart;
    DateTime? cEnd;
    DateTimeRange? pickedRange;

    if (tf == 'Custom Range') {
      final now = DateTime.now();
      pickedRange = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: now.add(const Duration(days: 365)),
        initialDateRange: customDateRange ??
            DateTimeRange(
              start: now.subtract(const Duration(days: 6)),
              end: now,
            ),
        helpText: 'Select Custom Date Range',
        builder: (context, child) {
          return Theme(
            data: Theme.of(context).copyWith(
              colorScheme: Theme.of(context).colorScheme.copyWith(
                    primary: StitchColors.primary,
                    onPrimary: Colors.white,
                  ),
            ),
            child: child!,
          );
        },
      );
      if (pickedRange == null) return;
      cStart = pickedRange.start;
      cEnd = pickedRange.end;
    }

    final perf = await repo.dashboardPerformance(
      businessId,
      tf,
      customStart: cStart,
      customEnd: cEnd,
    );
    if (!mounted) return;
    setState(() {
      totals = perf.totals;
      salesTrend = perf.salesTrend;
      purchasesTrend = perf.purchasesTrend;
      expensesTrend = perf.expensesTrend;
      revenueTrend = perf.revenueTrend;
      profitTrend = perf.profitTrend;
      comparisonLabel = perf.comparisonLabel;
      salesHistory = perf.salesHistory;
      profitHistory = perf.profitHistory;
      snapshotTimeframe = tf;
      if (tf == 'Custom Range') {
        customDateRange = pickedRange;
      } else {
        customDateRange = null;
      }
    });
  }

  Future<void> _showLowStockSheet() async {
    if (!SubscriptionService.instance.canAccessLowStockAlert) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Low Stock Alert & Inventory Reorder',
        description: 'Automatic minimum stock threshold alerts and restock order warnings.',
        requiredTier: SubscriptionTier.silver,
        bulletPoints: const [
          'Automatic low stock warnings and alerts',
          'Fast 1-tap reordering directly into purchase orders',
          'Available on Silver, Gold, and Business Pro plans',
        ],
      );
      return;
    }
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    final items = await Repository.instance.lowStockProducts(businessId);
    if (!mounted) return;
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.85,
        expand: false,
        builder: (ctx, scroll) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: StitchColors.warning.withValues(alpha: 0.15), shape: BoxShape.circle),
                    child: const Icon(Icons.warning_amber_rounded, color: StitchColors.warning, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Low Stock Products', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                        Text('${items.length} ${items.length == 1 ? "item needs" : "items need"} replenishment', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('No low stock products.'))
                    : ListView.separated(
                        controller: scroll,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx, i) {
                          final p = items[i];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                            subtitle: Text('SKU: ${p.sku ?? "—"} • Reorder point: ${p.lowStockThreshold}'),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(color: Colors.amber.shade100, borderRadius: BorderRadius.circular(6)),
                              child: Text('${p.stock} left', style: TextStyle(color: Colors.amber.shade900, fontWeight: FontWeight.w700, fontSize: 12)),
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                  label: const Text('Add Purchase / Restock'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _quick('Purchase');
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showOverdueSheet() async {
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    final items = await Repository.instance.overdueInvoices(businessId);
    if (!mounted) return;
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.85,
        expand: false,
        builder: (ctx, scroll) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: StitchColors.error.withValues(alpha: 0.15), shape: BoxShape.circle),
                    child: const Icon(Icons.access_time_rounded, color: StitchColors.error, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Overdue Invoices', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                        Text('${items.length} ${items.length == 1 ? "invoice is" : "invoices are"} past due date', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('No overdue invoices.'))
                    : ListView.separated(
                        controller: scroll,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx, i) {
                          final inv = items[i];
                          final due = inv.total - inv.amountPaid;
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(inv.number, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                            subtitle: Text('${inv.customerName ?? "Customer"} • Due: ${inv.dueDate ?? "—"}'),
                            trailing: Text('${formatPaise(due)}', style: const TextStyle(color: StitchColors.error, fontWeight: FontWeight.w800, fontSize: 14)),
                            onTap: () {
                              Navigator.pop(ctx);
                              Navigator.push(context, MaterialPageRoute(builder: (_) => InvoiceDetailScreen(invoiceId: inv.id!))).then((_) => _load());
                            },
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.call_received_rounded, size: 18),
                  label: const Text('Record Payment In'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _quick('Payment In');
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showOutOfStockSheet() async {
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    final items = await Repository.instance.outOfStockProducts(businessId);
    if (!mounted) return;
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.85,
        expand: false,
        builder: (ctx, scroll) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: StitchColors.error.withValues(alpha: 0.15), shape: BoxShape.circle),
                    child: const Icon(Icons.error_outline_rounded, color: StitchColors.error, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Out of Stock Products', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                        Text('${items.length} ${items.length == 1 ? "item has" : "items have"} 0 inventory', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('No out of stock products.'))
                    : ListView.separated(
                        controller: scroll,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx, i) {
                          final p = items[i];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                            subtitle: Text('SKU: ${p.sku ?? "—"}'),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(color: Colors.red.shade100, borderRadius: BorderRadius.circular(6)),
                              child: Text('0 in stock', style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.w700, fontSize: 12)),
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                  label: const Text('Add Purchase / Restock'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _quick('Purchase');
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showNearExpirySheet() async {
    if (!SubscriptionService.instance.canAccessNearExpiryAlert) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Near Expiry Alerts & Inventory Management',
        description: 'Track perishable batches, upcoming expiries, and prevent sales of outdated stock.',
        requiredTier: SubscriptionTier.gold,
        bulletPoints: const [
          'Proactive notifications for goods expiring soon',
          'Automatic warning prevention during sales invoicing',
          'Available on Gold and Business Pro plans',
        ],
      );
      return;
    }
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    final items = await Repository.instance.nearExpiryProducts(businessId);
    if (!mounted) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.65,
        minChildSize: 0.4,
        maxChildSize: 0.88,
        expand: false,
        builder: (ctx, scroll) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: const Color(0xFFD97706).withValues(alpha: 0.15), shape: BoxShape.circle),
                    child: const Icon(Icons.event_busy_rounded, color: Color(0xFFD97706), size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Near Expiry Products', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                        Text('${items.length} ${items.length == 1 ? "product needs" : "products need"} attention before expiry', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('No products near expiry.'))
                    : ListView.separated(
                        controller: scroll,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx, i) {
                          final p = items[i];
                          final expDate = parseIso(p.expiryDate);
                          final isExpired = expDate != null && expDate.isBefore(today);
                          final diffDays = expDate != null ? expDate.difference(today).inDays : 0;

                          final Color badgeColor;
                          final Color badgeBg;
                          final String badgeText;

                          if (isExpired) {
                            badgeColor = Colors.red.shade900;
                            badgeBg = Colors.red.shade100;
                            badgeText = 'Expired (${displayDate(p.expiryDate)})';
                          } else if (diffDays == 0) {
                            badgeColor = Colors.deepOrange.shade900;
                            badgeBg = Colors.deepOrange.shade100;
                            badgeText = 'Expires Today';
                          } else if (diffDays == 1) {
                            badgeColor = Colors.amber.shade900;
                            badgeBg = Colors.amber.shade100;
                            badgeText = 'Expires Tomorrow';
                          } else {
                            badgeColor = Colors.amber.shade900;
                            badgeBg = Colors.amber.shade100;
                            badgeText = 'In $diffDays days (${displayDate(p.expiryDate)})';
                          }

                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                            subtitle: Text('SKU: ${p.sku ?? "—"} • Stock: ${p.stock} ${p.unit} • ${formatPaise(p.salePrice)}'),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(6)),
                              child: Text(
                                badgeText,
                                style: TextStyle(color: badgeColor, fontWeight: FontWeight.w700, fontSize: 11),
                              ),
                            ),
                            onTap: () {
                              Navigator.pop(ctx);
                              if (p.id != null) {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => StockMovesScreen(productId: p.id!),
                                  ),
                                ).then((_) => _load());
                              }
                            },
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.inventory_2_outlined, size: 18),
                      label: const Text('Manage Items'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        widget.onSwitchTab?.call(2);
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                      label: const Text('Sell Stock'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const InvoiceBuilderScreen(),
                          ),
                        ).then((_) => _load());
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openNotificationsSheet() {
    final pendingSync = SyncEngine.instance.pendingCount;
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      backgroundColor: StitchColors.surface,
      clipBehavior: Clip.antiAlias,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
        child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [StitchColors.primary, Color(0xFF4F46E5)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Column(
                children: [
                  Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(2))),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(14)),
                        child: const Icon(Icons.notifications_active_rounded, color: Colors.white, size: 24),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text('Notifications',
                            style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (low > 0)
              _NotificationItemTile(
                icon: Icons.warning_amber_rounded,
                color: StitchColors.warning,
                title: 'Low Stock Alert',
                subtitle: '$low products have reached minimum reorder levels',
                actionLabel: 'View Products',
                onAction: () {
                  Navigator.pop(ctx);
                  _showLowStockSheet();
                },
              ),
            if (belowZero > 0)
              _NotificationItemTile(
                icon: Icons.inventory_2_outlined,
                color: StitchColors.error,
                title: 'Stock below zero',
                subtitle: '$belowZero ${belowZero == 1 ? 'product shows' : 'products show'} less than zero: more was sold than '
                    'recorded, often two phones selling the last pieces at the same time. Count them and adjust the stock.',
                actionLabel: 'View Items',
                onAction: () {
                  Navigator.pop(ctx);
                  _showOutOfStockSheet();
                },
              ),
            if (out > 0)
              _NotificationItemTile(
                icon: Icons.error_outline_rounded,
                color: StitchColors.error,
                title: 'Out of Stock Alert',
                subtitle: '$out products are completely depleted',
                actionLabel: 'View Items',
                onAction: () {
                  Navigator.pop(ctx);
                  _showOutOfStockSheet();
                },
              ),
            if (nearExpiryCount > 0)
              _NotificationItemTile(
                icon: Icons.event_busy_rounded,
                color: const Color(0xFFD97706),
                title: 'Near Expiry Alert',
                subtitle: '$nearExpiryCount products are expiring within 30 days or expired',
                actionLabel: 'View Products',
                onAction: () {
                  Navigator.pop(ctx);
                  _showNearExpirySheet();
                },
              ),
            if (overdueCount > 0)
              _NotificationItemTile(
                icon: Icons.access_time_rounded,
                color: StitchColors.error,
                title: 'Overdue Invoices Alert',
                subtitle: '$overdueCount ${overdueCount == 1 ? 'invoice' : 'invoices'} totaling ${formatPaise(overdueAmount)} ${overdueCount == 1 ? 'is' : 'are'} past due',
                actionLabel: 'View Invoices',
                onAction: () {
                  Navigator.pop(ctx);
                  _showOverdueSheet();
                },
              ),
            if (pendingSync > 0)
              _NotificationItemTile(
                icon: Icons.sync_problem_rounded,
                color: const Color(0xFF3F51B5),
                title: 'Pending Cloud Sync',
                subtitle: '$pendingSync changes queued locally for cloud sync',
                actionLabel: 'Sync Now',
                onAction: () async {
                  Navigator.pop(ctx);
                  await SyncProgressScreen.run(context);
                  await _load();
                },
              ),
            if (pendingRestockCount > 0)
              _NotificationItemTile(
                icon: Icons.price_change_outlined,
                color: const Color(0xFF0D9488),
                title: 'New Stock Price & Expiry Review',
                subtitle: '$pendingRestockCount restocked items require selling price or expiry review',
                actionLabel: 'Review & Set',
                onAction: () async {
                  final session = context.read<Session>();
                  final bizId = session.businessId;
                  Navigator.pop(ctx);
                  if (bizId != null) {
                    await RestockPriceUpdateSheet.showPending(context, businessId: bizId);
                    await _load();
                  }
                },
              ),
            if (low == 0 && out == 0 && nearExpiryCount == 0 && overdueCount == 0 && pendingSync == 0 && pendingRestockCount == 0)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(14)),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_rounded, color: Colors.green.shade700, size: 28),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('All Caught Up!', style: TextStyle(fontWeight: FontWeight.w700, color: Colors.green.shade900, fontSize: 15)),
                          const SizedBox(height: 2),
                          Text('Stock levels healthy, no overdue invoices, and all records are synced.', style: TextStyle(color: Colors.green.shade800, fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    DashboardScreen.openAlerts = _openNotificationsSheet;
    RestockNotificationService.instance.addListener(_onRestockChanged);
    _lifecycle = AppLifecycleListener(onResume: _refreshDayPart);
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => _refreshDayPart());
    _load();
  }

  void _onRestockChanged() {
    if (mounted) {
      _load();
    }
  }

  @override
  void dispose() {
    if (DashboardScreen.openAlerts == _openNotificationsSheet) DashboardScreen.openAlerts = null;
    RestockNotificationService.instance.removeListener(_onRestockChanged);
    _fab.dispose();
    _lifecycle?.dispose();
    _clock?.cancel();
    super.dispose();
  }

  void _quick(String action) {
    final session = context.read<Session>();
    if (action == 'Reports' && !session.can('view_reports')) {
      showAppMessage(context, 'Access Denied: Reports are restricted.', error: true);
      return;
    }
    if ((action == 'Purchase' || action == 'Purchase Order' || action == 'Supplier' || action == 'Expense' || action.startsWith('Expense:')) && !session.canViewCosts) {
      showAppMessage(context, 'Access Restricted: You do not have permission to manage purchases or expenses.', error: true);
      return;
    }
    if (action == 'Cash & Bank' && !session.canViewBankBalances) {
      showAppMessage(context, 'Access Restricted: You do not have permission to view cash and bank balances.', error: true);
      return;
    }
    if (action == 'Product' && !session.canManageInventory) {
      showAppMessage(context, 'Access Restricted: You do not have permission to edit catalog.', error: true);
      return;
    }
    if ((action == 'New Sale' || action == 'Quotation' || action == 'Estimate' || action == 'Sales Order') && !session.canCreateSales) {
      showAppMessage(context, 'Access Restricted: You do not have permission to create sales.', error: true);
      return;
    }
    final businessId = session.businessId!;
    final nav = Navigator.of(context);
    Future<void> onDone() async {
      await _load();
      widget.onDataChanged?.call();
    }

    if (action.startsWith('Expense:')) {
      final category = action.substring('Expense:'.length);
      showModalBottomSheet<void>(
        useSafeArea: true,
        context: context,
        isScrollControlled: true,
        builder: (_) => ExpenseFormSheet(
          onSaved: onDone,
          businessId: businessId,
          initialCategory: category,
        ),
      );
      return;
    }

    switch (action) {
      case 'New Sale':
        nav
            .push(
                MaterialPageRoute(builder: (_) => const InvoiceBuilderScreen()))
            .then((_) => onDone());
      case 'Payment In':
        nav
            .push(MaterialPageRoute(
                builder: (_) => const PaymentFormScreen(partyType: 'customer')))
            .then((_) => onDone());
      case 'Payment Out':
        nav
            .push(MaterialPageRoute(
                builder: (_) => const PaymentFormScreen(partyType: 'supplier')))
            .then((_) => onDone());
      case 'Purchase':
        nav
            .push(MaterialPageRoute(
                builder: (_) => const PurchaseBuilderScreen()))
            .then((_) => onDone());
      case 'Quotation':
      case 'Estimate':
        if (!SubscriptionService.instance.canAccessEstimates) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Estimates & Quotations',
            description: 'Create and send professional estimates and quotations. Available on Starter and above.',
            requiredTier: SubscriptionTier.starter,
            bulletPoints: const [
              'Create professional Estimates & Quotations',
              'Convert estimates to sales bills in 1 tap',
              'Sales & Purchase Returns (Credit/Debit Notes)',
              'Unlimited Sales & Purchase Bills',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const QuotationBuilderScreen()))
            .then((_) => onDone());
      case 'Order':
      case 'Orders':
        if (!SubscriptionService.instance.canAccessSalesOrders) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Orders Management',
            description: 'Sales and Purchase orders management is available on Silver and higher plans.',
            requiredTier: SubscriptionTier.silver,
            bulletPoints: const [
              'Sales & Purchase Orders lifecycle',
              'Delivery Challans & Dispatch slips',
              'E-Way Bill & E-Invoice integration',
              'Multi-device sync',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const OrdersScreen()))
            .then((_) => onDone());
      case 'Sales Order':
        if (!SubscriptionService.instance.canAccessSalesOrders) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Sales Orders',
            description: 'Booking Sales Orders is available on Silver and higher plans.',
            requiredTier: SubscriptionTier.silver,
            bulletPoints: const [
              'Sales Orders with auto inventory booking',
              'Delivery Challan integration',
              'E-Way Bill & E-Invoice integration',
              'Multi-device sync',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const SalesOrderBuilderScreen()))
            .then((_) => onDone());
      case 'Purchase Order':
        if (!SubscriptionService.instance.canAccessPurchaseOrders) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Purchase Orders',
            description: 'Purchase Orders are available on Silver and higher plans.',
            requiredTier: SubscriptionTier.silver,
            bulletPoints: const [
              'Issue Purchase Orders to suppliers',
              'Auto convert PO to purchase bill upon delivery',
              'Track supplier order fulfillment',
              'Multi-device sync',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const PurchaseOrderBuilderScreen()))
            .then((_) => onDone());
      case 'Challan':
        if (!SubscriptionService.instance.canAccessDeliveryChallans) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Delivery Challans',
            description: 'Delivery Challans and goods dispatch notes are available on Silver and higher plans.',
            requiredTier: SubscriptionTier.silver,
            bulletPoints: const [
              'Delivery Challans & Dispatch slips',
              'Convert challan to tax invoice in 1 click',
              'E-Way Bill integration',
              'Multi-device sync',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const DeliveryChallanBuilderScreen()))
            .then((_) => onDone());
      case 'Credit Note':
        if (!SubscriptionService.instance.canAccessReturns) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Sales Return (Credit Note)',
            description: 'Credit Notes are available on the Starter plan and above.',
            requiredTier: SubscriptionTier.starter,
            bulletPoints: const [
              'Create Credit Notes & Sales Returns',
              'Automatic inventory restocking & ledger adjustment',
              'Estimates & Quotations',
              'Unlimited Sales & Purchase Bills',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const NoteBuilderScreen(partyType: 'customer')))
            .then((_) => onDone());
      case 'Debit Note':
        if (!SubscriptionService.instance.canAccessReturns) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Purchase Return (Debit Note)',
            description: 'Debit Notes are available on the Starter plan and above.',
            requiredTier: SubscriptionTier.starter,
            bulletPoints: const [
              'Create Debit Notes & Purchase Returns',
              'Automatic inventory restocking & ledger adjustment',
              'Estimates & Quotations',
              'Unlimited Sales & Purchase Bills',
            ],
          );
          return;
        }
        nav
            .push(MaterialPageRoute(
                builder: (_) => const NoteBuilderScreen(partyType: 'supplier')))
            .then((_) => onDone());
      case 'Reports':
        nav.push(MaterialPageRoute(builder: (_) => const ReportsMenuScreen()));
      case 'GST Center':
        nav.push(MaterialPageRoute(builder: (_) => const GstCenterScreen()));
      case 'Cash & Bank':
        if (!SubscriptionService.instance.canAccessBankManagement) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Cash & Bank Management',
            description: 'Bank account tracking, reconciliation, and cash accounts are available on Silver and higher plans.',
            requiredTier: SubscriptionTier.silver,
            bulletPoints: const [
              'Multiple Bank Accounts & Cash Drawers',
              'Bank-to-Bank and Cash Contra transfers',
              'Cheque clearing & reconciliation',
              'Cash Flow Statement & Daybook',
            ],
          );
          return;
        }
        nav.push(MaterialPageRoute(builder: (_) => const CashBankHubScreen())).then((_) => onDone());
      case 'Expense':
        showExpenseCategoryPicker(
          context,
          businessId: businessId,
          onSaved: onDone,
        );
      default:
        showModalBottomSheet<void>(
          showDragHandle: false,
          useSafeArea: true,
            context: context,
            isScrollControlled: true,
            builder: (_) => switch (action) {
                  'Party' =>
                    CustomerFormSheet(onSaved: onDone, businessId: businessId),
                  'Customer' =>
                    CustomerFormSheet(onSaved: onDone, businessId: businessId),
                  'Supplier' =>
                    SupplierFormSheet(onSaved: onDone, businessId: businessId),
                  'Product' => ProductFormSheet(
                      onSaved: onDone,
                      businessId: businessId,
                      onSavedProduct: (_) {}),
                  _ => const SizedBox.shrink(),
                });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = totals;
    final profitToday = t == null
        ? 0
        : t['taxableToday']! - t['cogsToday']! - t['expensesToday']!;
    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: _fab.handle,
        child: _ReferenceDashboard(
        business: business,
        totals: t,
        profitToday: profitToday,
        low: low,
        out: out,
        overdueCount: overdueCount,
        overdueAmount: overdueAmount,
        receivables: receivables,
        payables: payables,
        snapshotTimeframe: snapshotTimeframe,
        customDateRange: customDateRange,
        salesHistory: salesHistory,
        profitHistory: profitHistory,
        salesTrend: salesTrend,
        purchasesTrend: purchasesTrend,
        expensesTrend: expensesTrend,
        revenueTrend: revenueTrend,
        profitTrend: profitTrend,
        comparisonLabel: comparisonLabel,
        recent: recent,
        onViewAllTransactions: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const TransactionListScreen(),
            ),
          ).then((_) => _load());
        },
        onQuick: _quick,
        onRefresh: _load,
        onSelectTimeframe: _loadTotalsForTimeframe,
        onOpenNotifications: _openNotificationsSheet,
        onShowLowStock: _showLowStockSheet,
        onShowOverdue: _showOverdueSheet,
        onShowOutOfStock: _showOutOfStockSheet,
        nearExpiryCount: nearExpiryCount,
        onShowNearExpiry: _showNearExpirySheet,
        pendingRestockCount: pendingRestockCount,
        onShowRestockReview: () async {
          final session = context.read<Session>();
          final bizId = session.businessId;
          if (bizId != null) {
            await RestockPriceUpdateSheet.showPending(context, businessId: bizId);
            await _load();
          }
        },
        onSwitchBusiness: () => showBusinessSwitcher(context).then((changed) {
          if (changed == true) _load();
        }),
      ),
      ),
      floatingActionButton: HideableFab(
        visible: _fab,
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.extended(
            heroTag: 'fab_dashboard_one_click_sale',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const InvoiceBuilderScreen()),
              ).then((_) => _load());
            },
            backgroundColor: const Color(0xFF10B981),
            icon: const Icon(Icons.add_shopping_cart_rounded, color: Colors.white, size: 20),
            label: Text(
              context.l10n.text('sale'),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 14,
                letterSpacing: 0.3,
              ),
            ),
            elevation: 4,
          ),
          const SizedBox(height: 12),
          FloatingActionButton(
            heroTag: 'fab_dashboard_quick_actions',
            onPressed: () => _showAddMenu(context),
            backgroundColor: StitchColors.primary,
            child: const Icon(Icons.add_rounded, color: Colors.white, size: 30),
          ),
        ],
      ),
      ),
    );
  }

  void _showAddMenu(BuildContext context) {
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final l10n = ctx.l10n;
        final bottomInset = MediaQuery.of(ctx).padding.bottom;
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + bottomInset),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 12),
                  child: Text(
                    l10n.text('quick_actions'),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                  ),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _actionItem(ctx, Icons.shopping_bag_outlined, l10n.text('purchase'), 'Purchase', const Color(0xFF2E7D32)),
                  _actionItem(ctx, Icons.description_outlined, l10n.text('estimate'), 'Estimate', const Color(0xFF0288D1)),
                  _actionItem(ctx, Icons.call_received_rounded, l10n.text('payment_in'), 'Payment In', const Color(0xFF3F51B5)),
                  _actionItem(ctx, Icons.call_made_rounded, l10n.text('payment_out'), 'Payment Out', const Color(0xFFE65100)),
                ]),
                const SizedBox(height: 14),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _actionItem(ctx, Icons.assignment_outlined, l10n.text('sell_order'), 'Sales Order', const Color(0xFF5E35B1)),
                  _actionItem(ctx, Icons.inventory_2_outlined, l10n.text('purchase_order'), 'Purchase Order', const Color(0xFF00838F)),
                  _actionItem(ctx, Icons.local_shipping_outlined, l10n.text('challan'), 'Challan', const Color(0xFF0284C7)),
                  _actionItem(ctx, Icons.receipt_long_outlined, l10n.text('expense'), 'Expense', const Color(0xFFE53935)),
                ]),
                const SizedBox(height: 14),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _actionItem(ctx, Icons.assignment_return_outlined, 'Credit Note', 'Credit Note', const Color(0xFF00897B)),
                  _actionItem(ctx, Icons.assignment_returned_outlined, 'Debit Note', 'Debit Note', const Color(0xFF5E35B1)),
                  const SizedBox(width: 84),
                  const SizedBox(width: 84),
                ]),
                const SizedBox(height: 18),
                const Divider(height: 1),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 12),
                  child: Row(
                    children: [
                      const Icon(Icons.flash_on_rounded, size: 16, color: Color(0xFFE53935)),
                      const SizedBox(width: 6),
                      Text(
                        l10n.text('quick_expenses'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.textSecondary),
                      ),
                    ],
                  ),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _actionItem(ctx, Icons.apartment_rounded, l10n.text('rent'), 'Expense:Rent', const Color(0xFF3949AB)),
                  _actionItem(ctx, Icons.badge_outlined, l10n.text('staff_salary'), 'Expense:Staff Salary', const Color(0xFF00897B)),
                  _actionItem(ctx, Icons.build_outlined, l10n.text('maintenance'), 'Expense:Maintenance', const Color(0xFFE65100)),
                  _actionItem(ctx, Icons.edit_note_rounded, l10n.text('custom'), 'Expense:Custom', const Color(0xFF8E24AA)),
                ]),
              ],
            )),
          ),
        );
      },
    );
  }

  Widget _actionItem(BuildContext context, IconData icon, String label, String action, Color color) => InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          Navigator.pop(context);
          _quick(action);
        },
        child: SizedBox(
          width: 84,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: Icon(icon, color: color, size: 24),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: StitchColors.textPrimary),
              ),
            ],
          ),
        ),
      );
}

class _ReferenceDashboard extends StatelessWidget {
  const _ReferenceDashboard({
    required this.business,
    required this.totals,
    required this.profitToday,
    required this.low,
    required this.out,
    this.overdueCount = 0,
    this.overdueAmount = 0,
    this.receivables,
    this.payables,
    this.snapshotTimeframe = 'Today',
    this.customDateRange,
    required this.salesHistory,
    required this.profitHistory,
    this.salesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.purchasesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.expensesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.revenueTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.profitTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.comparisonLabel = 'vs yesterday',
    this.recent,
    this.onViewAllTransactions,
    required this.onQuick,
    required this.onRefresh,
    this.onSelectTimeframe,
    this.onOpenNotifications,
    this.onShowLowStock,
    this.onShowOverdue,
    this.onShowOutOfStock,
    this.nearExpiryCount = 0,
    this.onShowNearExpiry,
    this.pendingRestockCount = 0,
    this.onShowRestockReview,
    this.onSwitchBusiness,
  });

  final Business? business;
  final Map<String, int>? totals;
  final int profitToday;
  final int low;
  final int out;
  final int overdueCount;
  final int overdueAmount;
  final int nearExpiryCount;
  final int pendingRestockCount;
  final ReceivablesSummary? receivables;
  final PayablesSummary? payables;
  final String snapshotTimeframe;
  final DateTimeRange? customDateRange;
  final List<double> salesHistory;
  final List<double> profitHistory;
  final TrendInfo salesTrend;
  final TrendInfo purchasesTrend;
  final TrendInfo expensesTrend;
  final TrendInfo revenueTrend;
  final TrendInfo profitTrend;
  final String comparisonLabel;
  final List<TransactionRecord>? recent;
  final VoidCallback? onViewAllTransactions;
  final ValueChanged<String> onQuick;
  final Future<void> Function() onRefresh;
  final ValueChanged<String>? onSelectTimeframe;
  final VoidCallback? onOpenNotifications;
  final VoidCallback? onShowLowStock;
  final VoidCallback? onShowOverdue;
  final VoidCallback? onShowOutOfStock;
  final VoidCallback? onShowNearExpiry;
  final VoidCallback? onShowRestockReview;
  final VoidCallback? onSwitchBusiness;

  String amount(int? value) => value == null ? '₹0' : formatPaise(value);

  String _greeting(AppLocalizations l10n) {
    final hour = DateTime.now().hour;
    if (hour >= 4 && hour < 12) return l10n.text('good_morning');
    if (hour >= 12 && hour < 17) return l10n.text('good_afternoon');
    return l10n.text('good_evening');
  }

  String shortDate(DateTime date) => '${date.day} ${const [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec'
      ][date.month - 1]} ${date.year}';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final t = totals;
    final name = (business?.ownerName ?? '').trim().split(' ').first;
    final alertCount = (low > 0 ? 1 : 0) +
        (out > 0 ? 1 : 0) +
        (overdueCount > 0 ? 1 : 0) +
        (nearExpiryCount > 0 ? 1 : 0) +
        (pendingRestockCount > 0 ? 1 : 0);

    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, kFabListClearance),
        children: [
          const ThisPhoneSyncBanner(),
          // Header: wordmark on the left; search, alerts and the business
          // avatar as three equal 40 px round buttons, evenly spaced and
          // centred on one line.
          SizedBox(
            height: 44,
            child: Row(
              children: [
                RichText(
                  text: const TextSpan(
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: -0.5, color: StitchColors.textPrimary),
                    children: [
                      TextSpan(text: 'Bill'),
                      TextSpan(text: 'ket', style: TextStyle(color: StitchColors.primary)),
                    ],
                  ),
                ),
                if (context.watch<Session>().role != UserRole.owner) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: const Color(0xFFE2E8F0), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      context.watch<Session>().role.label,
                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: Color(0xFF475569)),
                    ),
                  ),
                ],
                const Spacer(),
                _HeaderButton(
                  icon: Icons.search_rounded,
                  tooltip: 'Search',
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchScreen())),
                ),
                const SizedBox(width: 10),
                _HeaderButton(
                  icon: Icons.notifications_none_rounded,
                  tooltip: 'Alerts & Notifications',
                  badge: alertCount,
                  onTap: onOpenNotifications,
                ),
                const SizedBox(width: 10),
                Tooltip(
                  message: 'Switch business: ${business?.name ?? 'My Business'}',
                  child: Material(
                    color: StitchColors.primary,
                    shape: const CircleBorder(),
                    child: InkWell(
                      onTap: onSwitchBusiness,
                      customBorder: const CircleBorder(),
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Center(
                          child: Text(
                            (business?.name.trim().isNotEmpty == true ? business!.name.trim()[0] : 'B').toUpperCase(),
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // Greeting gets the full width; the wave stays with the name
          // (non-breaking space) and the date sits on its own small line.
          Text(name.isEmpty ? '${_greeting(l10n)} 👋' : '${_greeting(l10n)}, $name 👋',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.5, height: 1.2)),
          const SizedBox(height: 6),
          Row(children: [
            const Icon(Icons.calendar_today_outlined, size: 14, color: StitchColors.textSecondary),
            const SizedBox(width: 6),
            Flexible(
              child: Text('${shortDate(DateTime.now())}  ·  ${l10n.text('business_summary')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, color: StitchColors.textSecondary, fontWeight: FontWeight.w500)),
            ),
          ]),
          const SizedBox(height: 20),

          _Snapshot(
            totals: t,
            amount: amount,
            timeframe: snapshotTimeframe,
            customDateRange: customDateRange,
            onSelectTimeframe: onSelectTimeframe,
            salesTrend: salesTrend,
            purchasesTrend: purchasesTrend,
            expensesTrend: expensesTrend,
          ),
          const SizedBox(height: 16),

          _CashFlowSummaryRow(
            receivables: receivables,
            payables: payables,
            onTapReceivables: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ReceivablesScreen()),
              ).then((_) => onRefresh());
            },
            onTapPayables: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const PayablesScreen()),
              ).then((_) => onRefresh());
            },
          ),
          const SizedBox(height: 28),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(l10n.text('business_overview'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              PopupMenuButton<String>(
                initialValue: (snapshotTimeframe == 'Today' ||
                        snapshotTimeframe == 'This Week' ||
                        snapshotTimeframe == 'This Month' ||
                        snapshotTimeframe == 'This Year')
                    ? snapshotTimeframe
                    : 'Custom Range',
                tooltip: 'Select timeframe',
                onSelected: (val) => onSelectTimeframe?.call(val),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                color: Colors.white,
                itemBuilder: (ctx) => [
                  PopupMenuItem(value: 'Today', child: Text(l10n.text('today'))),
                  PopupMenuItem(value: 'This Week', child: Text(l10n.text('this_week'))),
                  PopupMenuItem(value: 'This Month', child: Text(l10n.text('this_month'))),
                  PopupMenuItem(value: 'This Year', child: Text(l10n.text('this_year'))),
                  PopupMenuItem(
                    value: 'Custom Range',
                    child: Row(
                      children: [
                        const Icon(Icons.date_range_rounded, size: 16, color: StitchColors.primary),
                        const SizedBox(width: 8),
                        Text(l10n.text('custom_range')),
                      ],
                    ),
                  ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: StitchColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: StitchColors.primary.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        snapshotTimeframe == 'Today'
                            ? l10n.text('today')
                            : (snapshotTimeframe == 'This Week'
                                ? l10n.text('this_week')
                                : (snapshotTimeframe == 'This Month'
                                    ? l10n.text('this_month')
                                    : (snapshotTimeframe == 'This Year'
                                        ? l10n.text('this_year')
                                        : (customDateRange != null
                                            ? _formatDateRange(customDateRange!)
                                            : l10n.text('custom_range'))))),
                        style: const TextStyle(color: StitchColors.primary, fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.keyboard_arrow_down_rounded, color: StitchColors.primary, size: 16),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
                child: _OverviewCard(
                    label: l10n.text('revenue'),
                    value: formatPaise(totals?['taxableToday'] ?? 0),
                    change: revenueTrend.isFlat ? 'No change $comparisonLabel' : '${revenueTrend.formatted} $comparisonLabel',
                    data: salesHistory,
                    isNegative: revenueTrend.isNegative,
                    flat: revenueTrend.isFlat,
                    color: revenueTrend.isFlat
                        ? StitchColors.textSecondary
                        : (revenueTrend.isNegative ? const Color(0xFFE53935) : const Color(0xFF00C853)))),
            const SizedBox(width: 16),
            Expanded(
                child: _OverviewCard(
                    // A loss is shown as "Net Loss ₹X" in red, never hidden as 0:
                    // the owner must see when bills are sold below cost or
                    // expenses are higher than the margin.
                    label: context.watch<Session>().canViewPL && profitToday < 0
                        ? l10n.text('net_loss')
                        : l10n.text('net_profit'),
                    value: context.watch<Session>().canViewPL ? formatPaise(profitToday.abs()) : '••••',
                    change: !context.watch<Session>().canViewPL
                        ? 'Restricted'
                        : (profitTrend.isFlat ? 'No change $comparisonLabel' : '${profitTrend.formatted} $comparisonLabel'),
                    data: context.watch<Session>().canViewPL ? profitHistory : const [],
                    isNegative: profitToday < 0,
                    flat: profitTrend.isFlat || !context.watch<Session>().canViewPL,
                    color: profitToday < 0
                        ? const Color(0xFFE53935)
                        : (profitTrend.isFlat ? StitchColors.textSecondary : const Color(0xFF00C853)))),
          ]),
          const SizedBox(height: 32),

          Text(l10n.text('quick_actions'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 16),
          GridView.count(
            crossAxisCount: 4,
            childAspectRatio: 0.84,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _ReferenceAction(Icons.shopping_cart_outlined, l10n.text('sale'), 'New Sale', onQuick, color: const Color(0xFF3F51B5)),
              _ReferenceAction(Icons.shopping_bag_outlined, l10n.text('purchase'), 'Purchase', onQuick, color: const Color(0xFF2E7D32)),
              _ReferenceAction(Icons.receipt_long_outlined, l10n.text('expense'), 'Expense', onQuick, color: const Color(0xFFE53935)),
              _ReferenceAction(Icons.account_balance_outlined, l10n.text('gst'), 'GST Center', onQuick, color: const Color(0xFF00897B)),
              _ReferenceAction(Icons.account_balance_wallet_outlined, l10n.text('cash_bank'), 'Cash & Bank', onQuick, color: const Color(0xFF1B5E20)),
              _ReferenceAction(Icons.inventory_2_outlined, l10n.text('item'), 'Product', onQuick, color: const Color(0xFF7B1FA2)),
              _ReferenceAction(Icons.description_outlined, l10n.text('estimate'), 'Estimate', onQuick, color: const Color(0xFF0288D1)),
              _ReferenceAction(Icons.assignment_outlined, l10n.text('order'), 'Orders', onQuick, color: const Color(0xFFE65100)),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: StitchColors.outline.withValues(alpha: 0.7)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.flash_on_rounded, size: 16, color: Color(0xFFE53935)),
                    const SizedBox(width: 6),
                    Text(
                      l10n.text('quick_expenses'),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.textPrimary),
                    ),
                    const Spacer(),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(0, 0),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => onQuick('Expense'),
                      child: Text(
                        l10n.text('view_all'),
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFFE53935)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _QuickExpenseDashboardChip(
                      label: l10n.text('rent'),
                      icon: Icons.apartment_rounded,
                      color: const Color(0xFF3949AB),
                      onTap: () => onQuick('Expense:Rent'),
                    ),
                    const SizedBox(width: 8),
                    _QuickExpenseDashboardChip(
                      label: l10n.text('staff_salary'),
                      icon: Icons.badge_outlined,
                      color: const Color(0xFF00897B),
                      onTap: () => onQuick('Expense:Staff Salary'),
                    ),
                    const SizedBox(width: 8),
                    _QuickExpenseDashboardChip(
                      label: l10n.text('maintenance'),
                      icon: Icons.build_outlined,
                      color: const Color(0xFFE65100),
                      onTap: () => onQuick('Expense:Maintenance'),
                    ),
                    const SizedBox(width: 8),
                    _QuickExpenseDashboardChip(
                      label: l10n.text('custom'),
                      icon: Icons.edit_note_rounded,
                      color: const Color(0xFF8E24AA),
                      onTap: () => onQuick('Expense:Custom'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),

          Row(children: [
            Text(l10n.text('alerts_and_notifications'),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton(
              onPressed: onOpenNotifications,
              child: Row(children: [
                Text(l10n.text('view_all'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFF3F51B5))),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFF3F51B5)),
              ])),
          ]),
          const SizedBox(height: 8),
          low > 0
              ? _AlertRow(
                  icon: Icons.warning_amber_rounded,
                  color: const Color(0xFFF44336),
                  title: l10n.isBengali
                      ? 'কম স্টক: $low পণ্য'
                      : (l10n.isHindi ? 'कम स्टॉक: $low सामान' : 'Low stock: $low ${low == 1 ? 'product' : 'products'}'),
                  onTap: onShowLowStock)
              : _AlertRow(
                  icon: Icons.check_circle_outline_rounded,
                  color: const Color(0xFF16A34A),
                  calm: true,
                  title: l10n.isBengali
                      ? 'স্টক ঠিক আছে'
                      : (l10n.isHindi ? 'स्टॉक ठीक है' : 'Stock levels are fine')),
          const SizedBox(height: 12),
          _AlertRow(
              icon: overdueCount > 0 ? Icons.access_time_rounded : Icons.check_circle_outline_rounded,
              color: overdueCount > 0 ? const Color(0xFFFFA000) : const Color(0xFF16A34A),
              calm: overdueCount == 0,
              title: overdueCount > 0
                  ? (l10n.isBengali
                      ? 'বকেয়া: ${formatPaise(overdueAmount)} ($overdueCount বিল)'
                      : (l10n.isHindi
                          ? 'बकाया: ${formatPaise(overdueAmount)} ($overdueCount बिल)'
                          : 'Overdue: ${formatPaise(overdueAmount)} from $overdueCount ${overdueCount == 1 ? 'invoice' : 'invoices'}'))
                  : (l10n.isBengali
                      ? 'কোনো বকেয়া বিল নেই'
                      : (l10n.isHindi ? 'कोई बकाया बिल नहीं' : 'No overdue invoices')),
              onTap: overdueCount > 0 ? onShowOverdue : null),
          if (out > 0)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _AlertRow(
                    icon: Icons.error_outline_rounded,
                    color: const Color(0xFFF44336),
                    title: l10n.isBengali
                        ? 'স্টক শেষ: $out পণ্য'
                        : (l10n.isHindi ? 'स्टॉक खत्म: $out सामान' : 'Out of stock: $out ${out == 1 ? 'product' : 'products'}'),
                    onTap: onShowOutOfStock)),
          if (nearExpiryCount > 0)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _AlertRow(
                    icon: Icons.event_busy_rounded,
                    color: const Color(0xFFD97706),
                    title: l10n.isBengali
                        ? 'মেয়াদোত্তীর্ণের কাছাকাছি: $nearExpiryCount পণ্য'
                        : (l10n.isHindi ? 'एक्सपायरी के करीब: $nearExpiryCount सामान' : 'Near expiry: $nearExpiryCount ${nearExpiryCount == 1 ? 'product' : 'products'} expiring soon'),
                    onTap: onShowNearExpiry)),
          if (pendingRestockCount > 0)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _AlertRow(
                    icon: Icons.price_change_outlined,
                    color: const Color(0xFF0D9488),
                    title: l10n.isBengali
                        ? 'নতুন স্টকের মূল্য নির্ধারণ: $pendingRestockCount পণ্য'
                        : (l10n.isHindi
                            ? 'नए स्टॉक की कीमत तय करें: $pendingRestockCount सामान'
                            : 'Set new stock price & expiry: $pendingRestockCount ${pendingRestockCount == 1 ? 'item' : 'items'}'),
                    onTap: onShowRestockReview)),

          const SizedBox(height: 32),
          Row(children: [
            Text(l10n.text('recent_transactions'),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton(
              onPressed: onViewAllTransactions,
              child: Row(children: [
                Text(l10n.text('view_all'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.primary)),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right_rounded, size: 18, color: StitchColors.primary),
              ])),
          ]),
          const SizedBox(height: 8),
          if (recent == null || recent!.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: StitchColors.outline.withValues(alpha: 0.5)),
              ),
              child: Column(
                children: [
                  Icon(Icons.receipt_long_outlined, size: 40, color: Colors.grey.shade400),
                  const SizedBox(height: 8),
                  Text(l10n.text('no_transactions'),
                      style: const TextStyle(fontWeight: FontWeight.w600, color: StitchColors.textSecondary, fontSize: 14)),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      FilledButton.icon(
                        icon: const Icon(Icons.add_shopping_cart_rounded, size: 16),
                        label: Text(l10n.text('sale')),
                        onPressed: () => onQuick('New Sale'),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.shopping_bag_outlined, size: 16),
                        label: Text(l10n.text('purchase')),
                        onPressed: () => onQuick('Purchase'),
                      ),
                    ],
                  ),
                ],
              ),
            )
          else
            ...recent!.map((tx) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _DashboardTransactionRow(
                    transaction: tx,
                    onTap: () {
                      if (tx.type == TransactionType.sale && tx.refId != null) {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => InvoiceDetailScreen(invoiceId: tx.refId!)),
                        ).then((_) => onRefresh());
                      } else if (tx.type == TransactionType.purchase && tx.refId != null) {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => PurchaseDetailScreen(purchaseId: tx.refId!)),
                        ).then((_) => onRefresh());
                      } else if (tx.type == TransactionType.deliveryChallan && tx.refId != null) {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => DeliveryChallanDetailScreen(challanId: tx.refId!)),
                        ).then((_) => onRefresh());
                      } else if (tx.type == TransactionType.quotation && tx.refId != null) {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => QuotationDetailScreen(quotationId: tx.refId!)),
                        ).then((_) => onRefresh());
                      } else {
                        onViewAllTransactions?.call();
                      }
                    },
                  ),
                )),
        ],
      ),
    );
  }
}

class _DashboardTransactionRow extends StatelessWidget {
  const _DashboardTransactionRow({required this.transaction, required this.onTap});
  final TransactionRecord transaction;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (icon, bg, fg) = switch (transaction.type) {
      TransactionType.sale => (Icons.shopping_cart_outlined, const Color(0xFFE8F5E9), const Color(0xFF2E7D32)),
      TransactionType.purchase => (Icons.shopping_bag_outlined, const Color(0xFFE3F2FD), const Color(0xFF1565C0)),
      TransactionType.paymentIn => (Icons.call_received_rounded, const Color(0xFFE0F2F1), const Color(0xFF00695C)),
      TransactionType.paymentOut => (Icons.call_made_rounded, const Color(0xFFFFF3E0), const Color(0xFFE65100)),
      TransactionType.expense => (Icons.receipt_long_outlined, const Color(0xFFF3E5F5), const Color(0xFF7B1FA2)),
      _ => (Icons.description_outlined, const Color(0xFFECEFF1), const Color(0xFF455A64)),
    };

    final isPositive = transaction.isInflow;
    // A cancelled bill is not money in or out: show it quietly, struck out,
    // with no "Due".
    final cancelled = transaction.status.toLowerCase() == 'cancelled';
    final prefix = cancelled ? '' : (isPositive ? '+' : '-');
    final amountColor = cancelled
        ? StitchColors.textSecondary
        : (isPositive ? StitchColors.success : StitchColors.error);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: StitchColors.outline.withValues(alpha: 0.5)),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 4, offset: const Offset(0, 2)),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: Icon(icon, color: fg, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    transaction.number,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: StitchColors.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${transaction.partyName ?? transaction.typeLabel} • ${displayDate(transaction.date)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  cancelled && transaction.amount == 0 ? '—' : '$prefix${formatPaise(transaction.amount)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: amountColor,
                    decoration: cancelled && transaction.amount != 0 ? TextDecoration.lineThrough : null,
                  ),
                ),
                if (cancelled)
                  const SizedBox.shrink()
                else if (transaction.type == TransactionType.sale &&
                    transaction.paidAmount != null &&
                    transaction.paidAmount! > 0 &&
                    transaction.paidAmount! < transaction.amount) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Recv: ${formatPaise(transaction.paidAmount!)}',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 10.5, color: StitchColors.success),
                  ),
                  Text(
                    'Due: ${formatPaise(transaction.outstandingAmount ?? (transaction.amount - transaction.paidAmount!))}',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 10.5, color: Color(0xFFD97706)),
                  ),
                ] else if (transaction.type == TransactionType.sale &&
                    (transaction.status == 'Unpaid' || (transaction.paidAmount != null && transaction.paidAmount == 0))) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Due: ${formatPaise(transaction.amount)}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 10.5, color: StitchColors.error),
                  ),
                ],
                const SizedBox(height: 2),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: transaction.status == 'Partially paid'
                        ? const Color(0xFFFEF3C7)
                        : (transaction.status == 'Paid' || transaction.status == 'Completed')
                            ? const Color(0xFFE8F5E9)
                            : transaction.status == 'Unpaid'
                                ? const Color(0xFFFEE2E2)
                                : Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(4),
                    border: transaction.status == 'Partially paid'
                        ? Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.3))
                        : transaction.status == 'Unpaid'
                            ? Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.2))
                            : null,
                  ),
                  child: Text(
                    transaction.status,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: transaction.status == 'Partially paid'
                          ? const Color(0xFFB45309)
                          : (transaction.status == 'Paid' || transaction.status == 'Completed')
                              ? const Color(0xFF2E7D32)
                              : transaction.status == 'Unpaid'
                                  ? const Color(0xFFDC2626)
                                  : Colors.grey.shade700,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _formatDateRange(DateTimeRange range) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final s = range.start;
  final e = range.end;
  return '${s.day} ${months[s.month - 1]} - ${e.day} ${months[e.month - 1]}';
}

class _Snapshot extends StatelessWidget {
  const _Snapshot({
    required this.totals,
    required this.amount,
    required this.timeframe,
    this.customDateRange,
    required this.onSelectTimeframe,
    this.salesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.purchasesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
    this.expensesTrend = const TrendInfo(percent: 0, isNegative: false, formatted: '0.0%'),
  });
  final Map<String, int>? totals;
  final String Function(int?) amount;
  final String timeframe;
  final DateTimeRange? customDateRange;
  final ValueChanged<String>? onSelectTimeframe;
  final TrendInfo salesTrend;
  final TrendInfo purchasesTrend;
  final TrendInfo expensesTrend;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final timeframeLabel = switch (timeframe) {
      'Today' => l10n.text('today'),
      'This Week' => l10n.text('this_week'),
      'This Month' => l10n.text('this_month'),
      'This Year' => l10n.text('this_year'),
      'Custom Range' => customDateRange != null
          ? _formatDateRange(customDateRange!)
          : l10n.text('custom_range'),
      _ => timeframe,
    };
    final snapshotTitle = timeframe == 'Today'
        ? l10n.text('todays_snapshot')
        : (timeframe == 'Custom Range'
            ? (customDateRange != null
                ? 'Snapshot (${_formatDateRange(customDateRange!)})'
                : l10n.text('custom_range'))
            : (l10n.isHindi || l10n.isBengali
                ? '$timeframeLabel ${l10n.text('snapshot')}'
                : "$timeframe's ${l10n.text('snapshot')}"));

    return Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF1A237E), Color(0xFF3F51B5)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF3F51B5).withValues(alpha: 0.3),
                blurRadius: 15,
                offset: const Offset(0, 8),
              )
            ]),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(snapshotTitle,
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
                PopupMenuButton<String>(
                  initialValue: (timeframe == 'Today' ||
                          timeframe == 'This Week' ||
                          timeframe == 'This Month' ||
                          timeframe == 'This Year')
                      ? timeframe
                      : 'Custom Range',
                  tooltip: 'Select timeframe',
                  onSelected: (val) => onSelectTimeframe?.call(val),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  color: Colors.white,
                  itemBuilder: (ctx) => [
                    PopupMenuItem(value: 'Today', child: Text(l10n.text('today'))),
                    PopupMenuItem(value: 'This Week', child: Text(l10n.text('this_week'))),
                    PopupMenuItem(value: 'This Month', child: Text(l10n.text('this_month'))),
                    PopupMenuItem(value: 'This Year', child: Text(l10n.text('this_year'))),
                    PopupMenuItem(
                      value: 'Custom Range',
                      child: Row(
                        children: [
                          const Icon(Icons.date_range_rounded, size: 16, color: StitchColors.primary),
                          const SizedBox(width: 8),
                          Text(l10n.text('custom_range')),
                        ],
                      ),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(children: [
                      Text(timeframeLabel, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(width: 4),
                      const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 16),
                    ]),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _SnapshotValue(l10n.text('sales'), amount(totals?['salesToday']), salesTrend.formatted, isNegative: salesTrend.isNegative, flat: salesTrend.isFlat),
                _SnapshotValue(l10n.text('purchases'), context.watch<Session>().canViewCosts ? amount(totals?['purchasesToday']) : '••••', context.watch<Session>().canViewCosts ? purchasesTrend.formatted : '—', isNegative: purchasesTrend.isNegative, flat: purchasesTrend.isFlat || !context.watch<Session>().canViewCosts),
                _SnapshotValue(l10n.text('expenses'), context.watch<Session>().canViewCosts ? amount(totals?['expensesToday']) : '••••', context.watch<Session>().canViewCosts ? expensesTrend.formatted : '—', isNegative: expensesTrend.isNegative, flat: expensesTrend.isFlat || !context.watch<Session>().canViewCosts),
              ],
            ),
          ],
        ),
      );
  }
}

class _SnapshotValue extends StatelessWidget {
  const _SnapshotValue(this.label, this.value, this.change, {this.isNegative = false, this.flat = false});
  final String label, value, change;
  final bool isNegative;
  /// Nothing changed (or hidden): a quiet grey "No change", not a green rise.
  final bool flat;

  @override
  Widget build(BuildContext context) {
    if (flat) {
      return Expanded(
        child: Column(children: [
          Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Colors.white.withValues(alpha: 0.85))),
          const SizedBox(height: 8),
          Text(value, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.25), width: 0.8),
            ),
            child: Text(change == '—' ? '—' : 'No change',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 11, fontWeight: FontWeight.w700)),
          ),
        ]),
      );
    }
    final badgeBg = isNegative
        ? const Color(0xFFFF5252).withValues(alpha: 0.22)
        : const Color(0xFF00E676).withValues(alpha: 0.20);
    final badgeBorder = isNegative
        ? const Color(0xFFFF8A80).withValues(alpha: 0.45)
        : const Color(0xFF69F0AE).withValues(alpha: 0.45);
    final badgeFg = isNegative
        ? const Color(0xFFFF8A80)
        : const Color(0xFF69F0AE);

    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Colors.white.withValues(alpha: 0.85),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: badgeBorder, width: 0.8),
              boxShadow: [
                BoxShadow(
                  color: isNegative
                      ? const Color(0xFFFF5252).withValues(alpha: 0.15)
                      : const Color(0xFF00E676).withValues(alpha: 0.15),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isNegative ? Icons.trending_down_rounded : Icons.trending_up_rounded,
                  size: 13,
                  color: badgeFg,
                ),
                const SizedBox(width: 4),
                Text(
                  change,
                  style: TextStyle(
                    color: badgeFg,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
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

class _CashFlowSummaryRow extends StatelessWidget {
  const _CashFlowSummaryRow({
    required this.receivables,
    required this.payables,
    required this.onTapReceivables,
    required this.onTapPayables,
  });

  final ReceivablesSummary? receivables;
  final PayablesSummary? payables;
  final VoidCallback onTapReceivables;
  final VoidCallback onTapPayables;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final canViewCosts = context.watch<Session>().canViewCosts;
    return Row(
      children: [
        Expanded(
          child: _CashFlowCard(
            title: l10n.text('to_collect'),
            amount: formatPaise(receivables?.totalReceivable ?? 0),
            subtitle: (receivables?.partyCount ?? 0) > 0
                ? '${receivables!.partyCount} ${l10n.isBengali ? 'পার্টি' : (l10n.isHindi ? (receivables!.partyCount == 1 ? 'पार्टी' : 'पार्टियां') : (receivables!.partyCount == 1 ? 'party' : 'parties'))}'
                : (l10n.isBengali ? 'কোনো বকেয়া নেই' : (l10n.isHindi ? 'कोई बकाया नहीं' : 'All clear')),
            badgeText: (receivables?.overdueCount ?? 0) > 0
                ? '${receivables!.overdueCount} ${l10n.text('overdue').toLowerCase()}'
                : null,
            icon: Icons.call_received_rounded,
            primaryColor: const Color(0xFF1B8A4C),
            bgColor: const Color(0xFFF1F8F4),
            borderColor: const Color(0xFFA5D6A7),
            onTap: onTapReceivables,
          ),
        ),
        if (canViewCosts) ...[
          const SizedBox(width: 12),
          Expanded(
            child: _CashFlowCard(
              title: l10n.text('to_pay'),
              amount: formatPaise(payables?.totalPayable ?? 0),
              subtitle: (payables?.partyCount ?? 0) > 0
                  ? '${payables!.partyCount} ${l10n.isBengali ? 'সাপ্লায়ার' : (l10n.isHindi ? 'सप्लायर' : (payables!.partyCount == 1 ? 'supplier' : 'suppliers'))}'
                  : (l10n.isBengali ? 'কোনো দেনা নেই' : (l10n.isHindi ? 'कोई देनदारी नहीं' : 'All clear')),
              icon: Icons.call_made_rounded,
              primaryColor: const Color(0xFFC62828),
              bgColor: const Color(0xFFFDF4F4),
              borderColor: const Color(0xFFFFCDD2),
              onTap: onTapPayables,
            ),
          ),
        ],
      ],
    );
  }
}

class _CashFlowCard extends StatelessWidget {
  const _CashFlowCard({
    required this.title,
    required this.amount,
    required this.subtitle,
    required this.icon,
    required this.primaryColor,
    required this.bgColor,
    required this.borderColor,
    required this.onTap,
    this.badgeText,
  });

  final String title;
  final String amount;
  final String subtitle;
  final String? badgeText;
  final IconData icon;
  final Color primaryColor;
  final Color bgColor;
  final Color borderColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor, width: 1),
            boxShadow: [
              BoxShadow(
                color: primaryColor.withValues(alpha: 0.04),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: primaryColor.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(icon, size: 14, color: primaryColor),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        title,
                        style: TextStyle(
                          color: primaryColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ],
                  ),
                  Icon(Icons.chevron_right_rounded, size: 16, color: primaryColor.withValues(alpha: 0.7)),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                amount,
                style: TextStyle(
                  color: primaryColor.withValues(alpha: 0.95),
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade700,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (badgeText != null) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFEBEE),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: const Color(0xFFFFCDD2), width: 0.5),
                      ),
                      child: Text(
                        badgeText!,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Color(0xFFC62828),
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({
    required this.label,
    required this.value,
    required this.change,
    required this.color,
    required this.data,
    this.isNegative = false,
    this.flat = false,
  });
  final String label, value, change;
  final Color color;
  final List<double> data;
  final bool isNegative;
  final bool flat;

  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: StitchColors.outline.withValues(alpha: 0.5)),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 8, offset: const Offset(0, 4)),
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: StitchColors.textSecondary))),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(6)),
            child: Icon(flat ? Icons.trending_flat_rounded : (isNegative ? Icons.trending_down_rounded : Icons.trending_up_rounded), color: color, size: 16),
          )
        ]),
        const SizedBox(height: 8),
        Text(value,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: StitchColors.textPrimary)),
        const SizedBox(height: 4),
        Row(children: [
          if (!flat) ...[
            Icon(isNegative ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 10, color: color),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(change,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: color,
                    fontSize: 10,
                    fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 12),
        SizedBox(height: 40, width: double.infinity, child: CustomPaint(painter: _SparklinePainter(color: color, data: data))),
      ]));
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter({required this.color, required this.data});
  final Color color;
  final List<double> data;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.isEmpty) return;

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [color.withValues(alpha: 0.2), color.withValues(alpha: 0.0)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));

    final effectiveData = data.length == 1 ? [data.first, data.first] : data;
    final path = Path();
    final double stepX = size.width / (effectiveData.length - 1);

    double maxVal = effectiveData.reduce((a, b) => a > b ? a : b);
    double minVal = effectiveData.reduce((a, b) => a < b ? a : b);
    if (maxVal == minVal) {
      if (maxVal == 0) {
        maxVal = 1;
        minVal = 0;
      } else {
        maxVal += 1;
        minVal -= 1;
      }
    }
    final double range = maxVal - minVal;

    for (var i = 0; i < effectiveData.length; i++) {
      final x = i * stepX;
      final y = size.height - ((effectiveData[i] - minVal) / range * size.height * 0.8 + size.height * 0.1);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    final fillPath = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(fillPath, fillPaint);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.data != data;
}

class _ReferenceAction extends StatefulWidget {
  const _ReferenceAction(this.icon, this.label, this.action, this.onTap,
      {required this.color});
  final IconData icon;
  final String label, action;
  final ValueChanged<String> onTap;
  final Color color;

  @override
  State<_ReferenceAction> createState() => _ReferenceActionState();
}

class _ReferenceActionState extends State<_ReferenceAction> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.color;
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      cursor: SystemMouseCursors.click,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, _isHovered ? -3 : 0, 0),
        decoration: BoxDecoration(
          color: _isHovered ? color.withValues(alpha: 0.05) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _isHovered
                ? color.withValues(alpha: 0.55)
                : StitchColors.outline.withValues(alpha: 0.7),
            width: _isHovered ? 1.5 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: _isHovered
                  ? color.withValues(alpha: 0.20)
                  : Colors.black.withValues(alpha: 0.02),
              blurRadius: _isHovered ? 12 : 4,
              offset: Offset(0, _isHovered ? 5 : 2),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => widget.onTap(widget.action),
            borderRadius: BorderRadius.circular(16),
            splashColor: color.withValues(alpha: 0.15),
            highlightColor: color.withValues(alpha: 0.08),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedScale(
                  scale: _isHovered ? 1.08 : 1.0,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: _isHovered ? 0.16 : 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(widget.icon, color: color, size: 24),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    widget.label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _isHovered ? color : StitchColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickExpenseDashboardChip extends StatelessWidget {
  const _QuickExpenseDashboardChip({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.25)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(height: 4),
              // Shrink long labels ("Maintenance", "Staff Salary") to fit,
              // even with large phone text, instead of cutting them off.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: color,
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

class _AlertRow extends StatelessWidget {
  const _AlertRow({
    required this.icon,
    required this.color,
    required this.title,
    this.onTap,
    this.calm = false,
  });
  final IconData icon;
  final Color color;
  final String title;
  final VoidCallback? onTap;
  /// Nothing needs attention: a quiet green row with no "View".
  final bool calm;

  @override
  Widget build(BuildContext context) => InkWell(
      onTap: calm ? null : onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: StitchColors.outline.withValues(alpha: 0.5)),
          ),
          child: Row(children: [
            Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color, size: 22)),
            const SizedBox(width: 16),
            Expanded(
                child: Text(title,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: calm ? FontWeight.w500 : FontWeight.w600,
                        color: calm ? StitchColors.textSecondary : StitchColors.textPrimary))),
            if (!calm && onTap != null)
              const Text('View',
                  style: TextStyle(
                      color: Color(0xFF3F51B5),
                      fontSize: 13,
                      fontWeight: FontWeight.w800))
          ])));
}

class _NotificationItemTile extends StatelessWidget {
  const _NotificationItemTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onAction,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: StitchColors.outline),
            ),
            child: Row(
              children: [
                Container(width: 4, height: 40, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4))),
                const SizedBox(width: 10),
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, color: color, size: 21),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: StitchColors.textPrimary)),
                      const SizedBox(height: 3),
                      Text(subtitle,
                          style: const TextStyle(color: StitchColors.textSecondary, fontSize: 12, height: 1.3)),
                      const SizedBox(height: 6),
                      Text(actionLabel,
                          style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: StitchColors.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A round 40 px header button (search, alerts) with an optional count badge.
class _HeaderButton extends StatelessWidget {
  const _HeaderButton({required this.icon, required this.tooltip, this.onTap, this.badge = 0});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final int badge;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: Colors.white,
            shape: CircleBorder(side: BorderSide(color: StitchColors.outline.withValues(alpha: 0.6))),
            child: InkWell(
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 40,
                height: 40,
                child: Icon(icon, size: 21, color: StitchColors.textPrimary),
              ),
            ),
          ),
          if (badge > 0)
            Positioned(
              right: -3,
              top: -3,
              child: IgnorePointer(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: StitchColors.error,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: Colors.white, width: 1.5),
                  ),
                  child: Text(
                    badge > 9 ? '9+' : '$badge',
                    style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w800, height: 1.1),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
