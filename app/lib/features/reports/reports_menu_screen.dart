import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/session.dart';
import '../../core/subscription_service.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart' show kFabListClearance;
import '../banking/cash_bank_hub_screen.dart';
import '../dashboard/payables_screen.dart';
import '../dashboard/receivables_screen.dart';
import '../gst/gst_center_screen.dart';
import '../shell/transaction_history_screen.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import 'balance_sheet_screen.dart';
import 'bill_wise_profit_screen.dart';
import 'day_book_screen.dart';
import 'party_statement_selector_screen.dart';
import 'pl_report_screen.dart';
import 'reports_screen.dart';
import 'sales_summary_report_screen.dart';
import 'stock_summary_report_screen.dart';
import 'tally_export_screen.dart';
import 'audit_trail_screen.dart';
import 'cashflow_report_screen.dart';

class ReportsMenuScreen extends StatelessWidget {
  const ReportsMenuScreen({super.key, this.isTab = false});
  final bool isTab;

  @override
  Widget build(BuildContext context) {
    final session = context.watch<Session>();
    final isCustomRole = session.role != UserRole.owner;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      // As a tab, the app's own top bar already says "Reports".
      appBar: isTab
          ? null
          : AppBar(
        title: const Text('Reports', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 19)),
        automaticallyImplyLeading: !isTab,
        actions: [
          if (isCustomRole)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    session.role.label,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF475569)),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: ListView(
        // As a tab, keep the last rows clear of the Sale and + buttons.
        padding: EdgeInsets.fromLTRB(16, 12, 16, isTab ? kFabListClearance : 40),
        children: [
          // Business Analytics & Insights Hero Banner (Owner/Admin/Accountant only)
          if (session.canViewPL) ...[
            _buildAnalyticsHeroBanner(context),
            const SizedBox(height: 20),
          ],

          // Section 1: POPULAR
          _buildSectionHeader('Popular'),
          const SizedBox(height: 8),
          _buildReportCardContainer([
            if (session.canViewPL)
              _ReportListItem(
                icon: Icons.receipt_long_outlined,
                title: 'Bill wise profit',
                onTap: () {
                  if (!SubscriptionService.instance.canAccessPLReport) {
                    UpgradePaywallSheet.show(
                      context,
                      featureName: 'Bill Wise Profit Analysis',
                      description: 'Analyze net margin and item-wise profit for every generated sales bill.',
                      requiredTier: SubscriptionTier.starter,
                      bulletPoints: const [
                        'Real-time gross and net profit per bill',
                        'Cost of goods sold vs sale price breakdown',
                        'Available on Starter, Silver, Gold, and Business Pro plans',
                      ],
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const BillWiseProfitScreen()));
                },
              ),
            _ReportListItem(
              icon: Icons.currency_rupee_rounded,
              title: 'Sales Summary',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SalesSummaryReportScreen())),
            ),
            _ReportListItem(
              icon: Icons.menu_book_outlined,
              title: 'Daybook',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DayBookScreen())),
            ),
            if (session.canViewPL)
              _ReportListItem(
                icon: Icons.trending_up_rounded,
                title: 'Profit and Loss',
                onTap: () {
                  if (!SubscriptionService.instance.canAccessPLReport) {
                    UpgradePaywallSheet.show(
                      context,
                      featureName: 'Profit & Loss Statement',
                      description: 'Track business profitability, gross margin, and operating overheads in real time.',
                      requiredTier: SubscriptionTier.starter,
                      bulletPoints: const [
                        'Sales revenue vs cost of goods sold',
                        'Operating expenses and net profit calculations',
                        'Available on Starter, Silver, Gold, and Business Pro plans',
                      ],
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const PLReportScreen()));
                },
              ),
            _ReportListItem(
              icon: Icons.badge_outlined,
              title: 'Party Statement (Ledger)',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PartyStatementSelectorScreen())),
            ),
            _ReportListItem(
              icon: Icons.inventory_2_outlined,
              title: 'Stock Summary',
              subtitle: 'A summary of price & stock of all items',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const StockSummaryReportScreen())),
            ),
            if (session.canViewPL)
              _ReportListItem(
                icon: Icons.balance_rounded,
                title: 'Balance Sheet',
                onTap: () {
                  if (!SubscriptionService.instance.canAccessBalanceSheet) {
                    UpgradePaywallSheet.show(
                      context,
                      featureName: 'Balance Sheet Financial Statement',
                      description: 'Full accounting module balance sheet covering current assets, liabilities, and net equity.',
                      requiredTier: SubscriptionTier.gold,
                      bulletPoints: const [
                        'Real-time balance sheet statement with double-entry reconciliation',
                        'Assets, liabilities, and capital equity ledger balances',
                        'Available on Gold and Business Pro plans',
                      ],
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const BalanceSheetScreen()));
                },
              ),
            if (session.canViewBankBalances)
              _ReportListItem(
                icon: Icons.swap_horiz_rounded,
                title: 'Cash Flow Statement',
                subtitle: 'Opening cash, money in, money out, and closing cash balances',
                onTap: () {
                  if (!SubscriptionService.instance.canAccessBankManagement) {
                    UpgradePaywallSheet.show(
                      context,
                      featureName: 'Cash Flow & Bank Analytics',
                      description: 'Track cash and bank liquidity, money in vs money out, and closing cash balances.',
                      requiredTier: SubscriptionTier.silver,
                      bulletPoints: const [
                        'Complete cash in vs cash out flow analysis',
                        'Bank balances and contra transfer tracking',
                        'Available on Silver, Gold, and Business Pro plans',
                      ],
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const CashflowReportScreen()));
                },
              ),
            if (session.canViewBankBalances)
              _ReportListItem(
                icon: Icons.account_balance_outlined,
                title: 'Cash and Bank (All Payments)',
                onTap: () {
                  if (!SubscriptionService.instance.canAccessBankManagement) {
                    UpgradePaywallSheet.show(
                      context,
                      featureName: 'Cash & Bank Management Hub',
                      description: 'Manage multiple bank accounts, track cheques, and record bank transfers.',
                      requiredTier: SubscriptionTier.silver,
                      bulletPoints: const [
                        'Multiple bank accounts & real-time balances',
                        'Cheque deposit, clearance & bounce tracking',
                        'Available on Silver, Gold, and Business Pro plans',
                      ],
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const CashBankHubScreen()));
                },
              ),
          ]),
          const SizedBox(height: 24),

          // Section 2: MORE
          _buildSectionHeader('More'),
          const SizedBox(height: 8),
          _buildReportCardContainer([
            _ReportListItem(
              icon: Icons.people_outline_rounded,
              title: 'Party Reports',
              onTap: () => _showPartyReportsModal(context),
            ),
            _ReportListItem(
              icon: Icons.widgets_outlined,
              title: 'Item Reports',
              onTap: () => _showItemReportsModal(context),
            ),
            _ReportListItem(
              icon: Icons.receipt_outlined,
              title: 'GST Reports',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const GstCenterScreen())),
            ),
            _ReportListItem(
              icon: Icons.shopping_cart_outlined,
              title: 'Transaction Reports',
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TransactionHistoryScreen())),
            ),
          ]),

          // Section 3: ACCOUNTING & SOFTWARE INTEGRATION
          if (session.canExportTally || session.role == UserRole.owner || session.role == UserRole.admin) ...[
            const SizedBox(height: 24),
            _buildSectionHeader('Accounting & Software Integration'),
            const SizedBox(height: 8),
            _buildReportCardContainer([
              if (session.canExportTally)
                _ReportListItem(
                  icon: Icons.integration_instructions_outlined,
                  title: 'Export to Tally Prime (Direct XML)',
                  subtitle: 'One-click XML import for TallyPrime & Tally.ERP 9 (Sales, Purchases, Ledgers)',
                  onTap: () {
                    if (!SubscriptionService.instance.canAccessTallyExport) {
                      UpgradePaywallSheet.show(
                        context,
                        featureName: 'Tally XML Export',
                        description: 'Export all sales, purchases, and party ledgers directly into Tally XML format.',
                        requiredTier: SubscriptionTier.silver,
                        bulletPoints: const [
                          'Direct XML export for TallyPrime & Tally.ERP 9',
                          'Auto-maps GST ledgers, parties, and voucher numbers',
                          'Available on Silver, Gold, and Business Pro plans',
                        ],
                      );
                      return;
                    }
                    Navigator.push(context, MaterialPageRoute(builder: (_) => const TallyExportScreen()));
                  },
                ),
              _ReportListItem(
                icon: Icons.verified_user_outlined,
                title: 'MCA Audit Trail & Edit Logs',
                subtitle: 'Continuous tamper-evident activity log, invoice edits & cancellations diffs',
                onTap: () {
                  if (!SubscriptionService.instance.canAccessSalesOrders) {
                    UpgradePaywallSheet.show(
                      context,
                      featureName: 'MCA Audit Trail & Edit Logs',
                      description: 'Continuous tamper-evident activity log, invoice edits & cancellations diffs.',
                      requiredTier: SubscriptionTier.silver,
                      bulletPoints: const [
                        'Ministry of Corporate Affairs compliant audit trail',
                        'Immutable logging of all creation, update, and deletion events',
                        'Available on Silver, Gold, and Business Pro plans',
                      ],
                    );
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const AuditTrailScreen()));
                },
              ),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _buildAnalyticsHeroBanner(BuildContext context) {
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ReportsScreen())),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF4F46E5), Color(0xFF6366F1)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF4F46E5).withValues(alpha: 0.25),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.insights_rounded, color: Colors.white, size: 24),
            ),
            const SizedBox(width: 14),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Business Analytics & Insights',
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: Colors.white),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Turnover trends, expenses & top selling items',
                    style: TextStyle(fontSize: 11.5, color: Colors.white70, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios_rounded, color: Colors.white, size: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w800,
          color: Color(0xFF64748B),
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _buildReportCardContainer(List<_ReportListItem> items) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: StitchColors.outline.withValues(alpha: 0.7)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            items[i],
            if (i < items.length - 1)
              const Divider(
                height: 1,
                thickness: 0.8,
                indent: 56,
                color: Color(0xFFF1F5F9),
              ),
          ],
        ],
      ),
    );
  }

  void _showPartyReportsModal(BuildContext context) {
    final canViewCosts = context.read<Session>().canViewCosts;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Party Reports', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            ListTile(
              leading: const Icon(Icons.badge_outlined, color: StitchColors.primary),
              title: const Text('Party Statement (Ledger)', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Complete chronological account statement'),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const PartyStatementSelectorScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.call_received_rounded, color: Color(0xFF1B8A4C)),
              title: const Text('All Receivables (Customer Balances)', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Customers with outstanding balance to collect'),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const ReceivablesScreen()));
              },
            ),
            if (canViewCosts)
              ListTile(
                leading: const Icon(Icons.call_made_rounded, color: Color(0xFFC62828)),
                title: const Text('All Payables (Supplier Balances)', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Suppliers with balance to pay'),
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const PayablesScreen()));
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showItemReportsModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Item & Inventory Reports', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            ListTile(
              leading: const Icon(Icons.inventory_2_outlined, color: StitchColors.primary),
              title: const Text('Stock Summary', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Inventory valuation and current quantities'),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const StockSummaryReportScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706)),
              title: const Text('Low Stock Alerts', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Items running below reorder threshold'),
              onTap: () {
                Navigator.pop(ctx);
                if (!SubscriptionService.instance.canAccessLowStockAlert) {
                  UpgradePaywallSheet.show(
                    context,
                    featureName: 'Low Stock Alerts',
                    description: 'Get automated warnings when item inventory falls below your reorder threshold.',
                    requiredTier: SubscriptionTier.silver,
                    bulletPoints: const [
                      'Custom minimum reorder stock thresholds per item',
                      'Instant alerts on dashboard and stock screens',
                      'Available on Silver, Gold, and Business Pro plans',
                    ],
                  );
                  return;
                }
                Navigator.push(context, MaterialPageRoute(builder: (_) => const StockSummaryReportScreen()));
              },
            ),
            ListTile(
              leading: const Icon(Icons.star_outline_rounded, color: Color(0xFF4F46E5)),
              title: const Text('Best Selling Products', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Top items ranked by volume & revenue'),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const ReportsScreen()));
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ReportListItem extends StatelessWidget {
  const _ReportListItem({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, color: const Color(0xFF5B4DBC), size: 22),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1E293B),
                        letterSpacing: -0.2,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: Colors.grey.shade500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, size: 20, color: Color(0xFF5B4DBC)),
            ],
          ),
        ),
      ),
    );
  }
}
