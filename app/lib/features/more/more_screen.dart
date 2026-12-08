import '../subscription/plan_gate.dart';
import '../../core/staff_permissions.dart';
import '../../core/login_guard.dart';
import '../../utils/type_to_confirm.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/models.dart';
import '../../core/session.dart';
import '../../data/app_database.dart';
import '../../data/repositories.dart';
import '../../sync/sync_engine.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../banking/cash_bank_hub_screen.dart';
import '../gst/gst_center_screen.dart';
import '../reports/reports_screen.dart';
import '../sales/invoice_list_tab.dart';
import '../settings/invoice_settings_screen.dart';
import '../reports/audit_trail_screen.dart';
import '../shell/business_edit_screen.dart';
import '../shell/business_switcher_sheet.dart';
import '../staff/staff_list_screen.dart';
import '../auth/login_screen.dart';
import '../auth/auth_flow.dart';
import '../backup/cloud_backup_sheet.dart';
import 'import_screen.dart';
import '../subscription/subscription_plans_screen.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../sales/hardware_scanner_dialog.dart';
import '../compliance/nic_credentials_sheet.dart';
import '../../core/subscription_service.dart';
import '../../l10n/app_localizations.dart';
import '../../core/error_reporter.dart';
import '../../core/rate_prompt.dart';

export '../customers/parties_tab.dart' show PartiesTab;

class _SettingsItem {
  final IconData icon;
  final String title;
  final List<String> searchKeywords;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool visible;
  final bool isDestructive;

  const _SettingsItem({
    required this.icon,
    required this.title,
    this.searchKeywords = const [],
    required this.onTap,
    this.trailing,
    this.visible = true,
    this.isDestructive = false,
  });
}

class MoreTab extends StatefulWidget {
  const MoreTab({super.key});
  @override
  State<MoreTab> createState() => _MoreTabState();
}

class _MoreTabState extends State<MoreTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  Business? business;

  Future<void> _load() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final b = await Repository.instance.getBusiness(businessId);
    await SyncEngine.instance.refreshPending();
    if (!mounted) return;
    setState(() => business = b);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<Session>();
    final l10n = context.l10n;
    final isBn = session.localeCode == 'bn';
    final isHi = session.localeCode == 'hi';
    String t(String en, String hi, String bn) {
      if (isBn) return bn;
      if (isHi) return hi;
      return en;
    }
    final biz = business;
    void nav(Widget screen) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen)).then((_) => _load());
    }

    final allItems = <_SettingsItem>[
      _SettingsItem(
        icon: session.isCloudLinked ? Icons.manage_accounts_rounded : Icons.login_rounded,
        title: session.isCloudLinked
            ? t('Account & sync', 'खाता और सिंक', 'অ্যাকাউন্ট ও সিঙ্ক')
            : t('Sign in to your account', 'अपने खाते में साइन इन करें', 'অ্যাকাউন্টে সাইন ইন করুন'),
        searchKeywords: const ['account', 'sync', 'sign in', 'login', 'logout', 'sign out', 'delete account', 'problems', 'cloud'],
        onTap: () {
          if (session.isCloudLinked) {
            _showCloudAccountDetails(context, session);
          } else {
            nav(const LoginScreen(isModal: true));
          }
        },
      ),
      _SettingsItem(
        icon: Icons.workspace_premium_rounded,
        title: t('Subscription & Plans', 'सब्सक्रिप्शन और प्लान', 'সাবস্ক্রিপশন ও প্ল্যান'),
        searchKeywords: const [
          'subscription', 'plans', 'plan', 'pricing', 'tier', 'upgrade', 'premium', 'pro', 'billing', 'license',
          'सब्सक्रिप्शन', 'प्लान', 'সাবস্ক্রিপশন', 'প্ল্যান'
        ],
        // Plans are bought by the owner.
        visible: !session.isStaff,
        onTap: () => nav(const SubscriptionPlansScreen()),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xFF2563EB).withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            SubscriptionService.instance.currentTier.displayName,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Color(0xFF2563EB),
            ),
          ),
        ),
      ),
      _SettingsItem(
        icon: Icons.swap_horiz_rounded,
        title: t('Switch business', 'व्यापार बदलें', 'ব্যবসা পরিবর্তন'),
        searchKeywords: const [
          'switch', 'business', 'company', 'shop', 'store', 'change', 'firm',
          'व्यापार', 'दुकान', 'ব্যবসা', 'দোকান'
        ],
        visible: session.canManageBusinessSettings,
        onTap: () => showBusinessSwitcher(context).then((changed) {
          if (changed == true) _load();
        }),
      ),
      _SettingsItem(
        icon: Icons.storefront_rounded,
        title: t('Business Profile & Details', 'व्यापार प्रोफ़ाइल व विवरण', 'ব্যবসার প্রোফাইল ও বিবরণ'),
        searchKeywords: const [
          'business', 'profile', 'edit', 'details', 'name', 'address', 'gstin', 'phone', 'logo', 'terms', 'bank',
          'कंपनी', 'प्रोफ़ाइल', 'विवरण', 'কোম্পানি', 'প্রোফাইল'
        ],
        visible: session.canManageBusinessSettings,
        onTap: () => nav(const BusinessEditScreen()),
      ),
      _SettingsItem(
        icon: Icons.receipt_long_outlined,
        title: t('All Transactions', 'सभी लेन-देन', 'সকল লেনদেন'),
        searchKeywords: const [
          'transactions', 'transaction', 'all', 'history', 'sales', 'purchases', 'invoices', 'bills', 'orders',
          'लेन-देन', 'बिक्री', 'खरीद', 'लेनदेन', 'বিক্রয়', 'ক্রয়'
        ],
        onTap: () => nav(const TransactionListScreen()),
      ),
      _SettingsItem(
        icon: Icons.account_balance_outlined,
        title: t('GST Compliance Center', 'जीएसटी केंद्र', 'জিএসটি কেন্দ্র'),
        searchKeywords: const [
          'gst', 'compliance', 'tax', 'gstr1', 'gstr3b', 'gstr-1', 'gstr-3b', 'returns', 'hsn', 'filing',
          'जीएसटी', 'टैक्स', 'জিএসটি', 'ট্যাক্স', 'কর'
        ],
        visible: session.canManageBusinessSettings || session.canExportTally,
        onTap: () => nav(const GstCenterScreen()),
      ),
      _SettingsItem(
        icon: Icons.account_balance_wallet_outlined,
        title: t('Cash & Bank Accounts Hub', 'कैश व बैंक खाते', 'ক্যাশ ও ব্যাংক অ্যাকাউন্ট'),
        searchKeywords: const [
          'cash', 'bank', 'accounts', 'wallet', 'balance', 'ledger', 'cheque', 'passbook', 'deposit', 'withdrawal',
          'कैश', 'बैंक', 'खाता', 'ক্যাশ', 'ব্যাংক', 'অ্যাকাউন্ট'
        ],
        visible: session.canViewBankBalances,
        onTap: () {
          if (!SubscriptionService.instance.canAccessBankManagement) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'Cash & Bank Accounts Hub',
              description: 'Multi-account bank books, cheque clearing registers, and cash ledgers.',
              requiredTier: SubscriptionTier.silver,
              bulletPoints: const [
                'Unlimited bank accounts and cash in hand registers',
                'Cheque status tracking (Pending, Cleared, Bounced)',
                'Available on Silver, Gold, and Business Pro plans',
              ],
            );
            return;
          }
          nav(const CashBankHubScreen());
        },
      ),
      _SettingsItem(
        icon: Icons.bar_chart_rounded,
        title: t('Reports & analytics', 'रिपोर्ट्स', 'রিপোর্ট ও विश्लेषण'),
        searchKeywords: const [
          'reports', 'analytics', 'profit', 'loss', 'p&l', 'daybook', 'sales report', 'stock', 'summary', 'chart',
          'रिपोर्ट', 'लाभ', 'हानि', 'রিপোর্ট', 'লাভ', 'ক্ষতি'
        ],
        visible: session.can('view_reports'),
        onTap: () => nav(const ReportsScreen()),
      ),
      _SettingsItem(
        icon: Icons.upload_file_rounded,
        title: t('Bulk import', 'डेटा आयात', 'বাল্ক আমদানি'),
        searchKeywords: const [
          'bulk', 'import', 'excel', 'csv', 'spreadsheet', 'parties', 'items', 'customers', 'upload',
          'आयात', 'एक्सेल', 'আমদানি', 'এক্সেল'
        ],
        visible: session.canManageBusinessSettings,
        onTap: () => nav(const ImportScreen()),
      ),
      _SettingsItem(
        icon: Icons.history_rounded,
        title: t('MCA Audit Trail', 'ऑडिट लॉग', 'অডিট লগ'),
        searchKeywords: const [
          'mca', 'audit', 'trail', 'log', 'history', 'compliance', 'security', 'timeline', 'activity',
          'ऑडिट', 'लॉग', 'অডিট', 'লগ'
        ],
        visible: session.canViewAuditTrail,
        onTap: () {
          if (!SubscriptionService.instance.canAccessAuditTrail) {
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
          nav(const AuditTrailScreen());
        },
      ),
      _SettingsItem(
        icon: Icons.cloud_upload_outlined,
        title: t('Cloud Backup & Restore', 'क्लाउड बैकअप व रिस्टोर', 'ক্লাউড ব্যাকআপ ও রিস্টোর'),
        searchKeywords: const [
          'cloud', 'backup', 'restore', 'aws', 's3', 'online', 'drive', 'save', 'sync',
          'क्लाउड', 'बैकअप', 'रिस्टोर', 'ক্লাউড', 'ব্যাকআপ', 'রিস্টোর'
        ],
        visible: session.canManageBusinessSettings,
        onTap: () {
          // Everyone can open it: a customer whose plan ended can still see and
          // restore their own backups. Making a new backup needs Starter or above.
          CloudBackupSheet.show(context);
        },
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: session.isCloudLinked
                ? const Color(0xFF16A34A).withValues(alpha: 0.1)
                : const Color(0xFF64748B).withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            session.isCloudLinked ? 'On' : 'Off',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: session.isCloudLinked ? const Color(0xFF16A34A) : const Color(0xFF64748B),
            ),
          ),
        ),
      ),
      _SettingsItem(
        icon: Icons.backup_outlined,
        title: t('Data Export & Archive', 'डेटा निर्यात व संग्रह', 'ডাটা এক্সপোর্ট ও আর্কাইভ'),
        searchKeywords: const [
          'data', 'export', 'archive', 'download', 'backup', 'tally', 'json', 'sqlite', 'zip',
          'डेटा', 'निर्यात', 'ডাটা', 'এক্সপোর্ট'
        ],
        visible: session.canManageBusinessSettings || session.canExportTally,
        onTap: () => nav(const BackupExportScreen()),
      ),
      _SettingsItem(
        icon: Icons.translate_rounded,
        title: 'Language / भाषा (${session.localeCode == 'bn' ? 'বাংলা' : (session.localeCode == 'hi' ? 'हिन्दी' : 'English')})',
        searchKeywords: const [
          'language', 'locale', 'english', 'hindi', 'bengali', 'translation', 'bhasha',
          'भाषा', 'हिन्दी', 'ইংরেজি', 'বাংলা', 'ভাষা'
        ],
        onTap: () => _languageSelector(context, session),
      ),
      _SettingsItem(
        icon: Icons.support_agent_rounded,
        title: t('Contact us (help & support)', 'संपर्क करें (सहायता)', 'যোগাযোগ করুন (সহায়তা)'),
        searchKeywords: const ['contact', 'help', 'support', 'call', 'phone', 'whatsapp', 'problem', 'issue', 'सहायता', 'संपर्क', 'যোগাযোগ'],
        onTap: () => _contactUs(context),
      ),
      _SettingsItem(
        icon: Icons.star_rate_rounded,
        title: t('Rate Billket on Google Play', 'Google Play पर Billket को रेट करें', 'Google Play-তে Billket রেট করুন'),
        searchKeywords: const ['rate', 'review', 'play store', 'stars', 'feedback', 'रेट', 'রেট'],
        onTap: () => RatePrompt.openStore(),
      ),
      _SettingsItem(
        icon: Icons.security_rounded,
        title: t('Screen security (block capture)', 'स्क्रीन सुरक्षा (स्क्रीनशॉट रोकें)', 'স্ক্রিন সুরক্ষা (ক্যাপচার রোধ)'),
        searchKeywords: const [
          'screen', 'security', 'screenshot', 'capture', 'privacy', 'block', 'protect',
          'स्क्रीन', 'सुरक्षा', 'स्क्रीनशॉट', 'স্ক্রিন', 'সুরক্ষা'
        ],
        onTap: () => session.setFlagSecure(!session.flagSecureEnabled),
        trailing: Switch(
          value: session.flagSecureEnabled,
          onChanged: (val) => session.setFlagSecure(val),
        ),
      ),
      _SettingsItem(
        icon: Icons.fingerprint_rounded,
        title: t('Biometric unlock (Fingerprint/Face)', 'बायोमेट्रिक अनलॉक', 'বায়োমেট্রিক আনলক'),
        searchKeywords: const [
          'biometric', 'fingerprint', 'face', 'faceid', 'touchid', 'unlock', 'security',
          'बायोमेट्रिक', 'फिंगरप्रिंट', 'বায়োমেট্রিক'
        ],
        visible: session.hasPin,
        onTap: () => session.setBiometricEnabled(!session.biometricEnabled),
        trailing: Switch(
          value: session.biometricEnabled,
          onChanged: (val) => session.setBiometricEnabled(val),
        ),
      ),
      _SettingsItem(
        icon: Icons.tune_rounded,
        title: t('Invoice settings', 'बिल सेटिंग्स', 'ইনভয়েস সেটিংস'),
        searchKeywords: const [
          'invoice', 'settings', 'bill', 'receipt', 'print', 'printer', 'thermal', 'template', 'prefix', 'customization',
          'billbook', 'theme', 'color', 'design', 'scanner', 'barcode', 'bluetooth', 'usb', 'hardware',
          'बिल', 'सेटिंग्स', 'प्रिंट', 'ইনভয়েস', 'রশিদ'
        ],
        visible: session.canManageBusinessSettings,
        onTap: () {
          if (!SubscriptionService.instance.canAccessInvoiceSettings) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'Invoice Settings & Customization',
              description: 'Customizing invoice designs, color themes, prefixes, and thermal printer layouts is available on Silver and higher plans.',
              requiredTier: SubscriptionTier.silver,
              bulletPoints: const [
                'Customize invoice color themes & headers',
                'Thermal printer & bill format customization',
                'E-Way Bill & E-Invoice integration',
                'Multi-user RBAC & multi-device sync',
              ],
            );
            return;
          }
          nav(const InvoiceSettingsScreen());
        },
      ),
      _SettingsItem(
        icon: Icons.account_balance_rounded,
        title: t('E-Invoice & E-Way Bill (NIC)', 'ई-इनवॉयस व ई-वे बिल (NIC)', 'ই-ইনভয়েস ও ই-ওয়ে বিল (NIC)'),
        searchKeywords: const [
          'einvoice', 'ewaybill', 'nic', 'compliance', 'irn', 'qr', 'portal', 'credentials', 'sandbox', 'gst',
          'ई-इनवॉयस', 'ई-वे बिल', 'জিএসটি', 'ই-ইনভয়েস'
        ],
        visible: session.canManageBusinessSettings,
        onTap: () {
          if (!SubscriptionService.instance.canAccessEInvoice) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'Government E-Invoice & E-Way Bill',
              description: 'Official NIC E-Invoice (IRN) and E-Way Bill integration via Sandbox.co.in is available on Silver and higher plans.',
              requiredTier: SubscriptionTier.silver,
              bulletPoints: const [
                'Instant B2B Government E-Invoice IRN & Signed QR',
                'NIC Standard Form EWB-01 E-Way Bill Generation',
                'Statutory distance calculation & validity tracking',
                '24-Hour statutory cancellation & portal sync',
              ],
            );
            return;
          }
          NicCredentialsSheet.show(context);
        },
      ),
      _SettingsItem(
        icon: Icons.qr_code_scanner_rounded,
        title: t('POS Hardware & Scanners', 'पीओएस हार्डवेयर व स्कैनर', 'পিওএস হার্ডওয়্যার ও স্ক্যানার'),
        searchKeywords: const [
          'pos', 'hardware', 'scanner', 'barcode', 'usb', 'bluetooth', 'gun', 'scan', 'device', 'laser',
          'हार्डवेयर', 'स्कैनर', 'বারকোড', 'স্ক্যানার'
        ],
        onTap: () {
          if (!SubscriptionService.instance.canAccessBarcode) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'POS Hardware & Scanners',
              description: 'USB and Bluetooth barcode scanners are available on Silver and higher plans.',
              requiredTier: SubscriptionTier.silver,
              bulletPoints: const [
                'USB & Bluetooth barcode scanner gun support',
                'Continuous rapid scanning in billing',
                'Batch & expiry tracking',
                'Low stock alerts & Stock transfer',
              ],
            );
            return;
          }
          HardwareScannerDialog.show(context);
        },
      ),
      _SettingsItem(
        icon: Icons.lock_rounded,
        title: session.hasPin
            ? t('App lock · PIN set', 'ऐप लॉक · पिन सेट है', 'অ্যাপ লক · পিন সেট আছে')
            : t('App lock (set PIN)', 'ऐप लॉक (पिन सेट करें)', 'অ্যাপ লক (পিন সেট করুন)'),
        searchKeywords: const [
          'lock', 'app lock', 'pin', 'passcode', 'password', 'security', 'protect',
          'पिन', 'ऐप लॉक', 'पासकोड', 'লক', 'পিন'
        ],
        onTap: () => _pinSettings(context),
      ),
      _SettingsItem(
        icon: Icons.badge_outlined,
        title: t('Staff & Role Permissions', 'स्टाफ व अनुमतियां', 'কর্মী ও অনুমতি'),
        searchKeywords: const [
          'staff', 'users', 'roles', 'permissions', 'team', 'employee', 'cashier', 'salesman', 'delivery', 'access',
          'स्टाफ', 'अनुमति', 'कर्मचारी', 'কর্মী', 'অনুমতি'
        ],
        visible: session.canManageStaff,
        onTap: () => nav(const StaffListScreen()),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: StitchColors.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            session.roleDisplayName,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: StitchColors.primary),
          ),
        ),
      ),
      _SettingsItem(
        icon: Icons.delete_forever_rounded,
        title: t('Delete Account & Data', 'खाता और डेटा हटाएं', 'অ্যাকাউন্ট ও ডাটা মুছুন'),
        searchKeywords: const [
          'delete', 'account', 'remove', 'erase', 'wipe', 'cancel', 'destroy',
          'हटाएं', 'खाता', 'डेटा', 'অ্যাকাউন্ট', 'মুছুন', 'ডাটা'
        ],
        isDestructive: true,
        // Only the owner can delete the account.
        visible: session.role == UserRole.owner,
        onTap: () => _confirmDeleteAccount(context, session),
      ),
    ];

    final isSearching = _searchQuery.trim().isNotEmpty;
    final query = _searchQuery.trim().toLowerCase();
    final visibleItems = allItems.where((i) => i.visible).toList();
    final filteredItems = isSearching
        ? visibleItems
            .where((item) =>
                item.title.toLowerCase().contains(query) ||
                item.searchKeywords.any((k) => k.toLowerCase().contains(query)))
            .toList()
        : visibleItems;

    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 90), children: [
      Row(children: [
        Expanded(
          child: Text(l10n.text('more'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        ),
        if (session.hasPin)
          TextButton.icon(
            onPressed: () => session.lock(),
            icon: const Icon(Icons.lock_outline_rounded, size: 16),
            label: Text(l10n.text('lock')),
          ),
      ]),
      const SizedBox(height: 10),
      _buildSearchBar(context, isBn, isHi),
      const SizedBox(height: 14),
      if (isSearching) ...[
        Padding(
          padding: const EdgeInsets.only(bottom: 10, left: 4, right: 4),
          child: Row(
            children: [
              Text(
                '${filteredItems.length} ${filteredItems.length == 1 ? t('setting found', 'सेटिंग मिली', 'সেটিংস পাওয়া গেছে') : t('settings found', 'सेटिंग्स मिलीं', 'সেটিংস পাওয়া গেছে')}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary),
              ),
              const Spacer(),
              InkWell(
                onTap: () {
                  _searchController.clear();
                  if (mounted) setState(() => _searchQuery = '');
                },
                child: Text(
                  t('Clear search', 'खोज हटाएं', 'অনুসন্ধান মুছুন'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.primary),
                ),
              ),
            ],
          ),
        ),
        if (filteredItems.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: StitchColors.surfaceVariant.withValues(alpha: 0.5),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.search_off_rounded, size: 36, color: StitchColors.textTertiary),
                ),
                const SizedBox(height: 14),
                Text(
                  t('No settings found', 'कोई सेटिंग नहीं मिली', 'কোনো সেটিংস পাওয়া যায়নি'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  t('No settings match "$_searchQuery".', '"$_searchQuery" के लिए कोई परिणाम नहीं मिला।', '"$_searchQuery"-এর জন্য কোনো সেটিংস মেলেনি।'),
                  style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () {
                    _searchController.clear();
                    if (mounted) setState(() => _searchQuery = '');
                  },
                  icon: const Icon(Icons.clear_rounded, size: 16),
                  label: Text(t('Clear search', 'खोज हटाएं', 'অনুসন্ধান মুছুন')),
                ),
              ],
            ),
          ),
      ] else ...[
        _buildProfileHeader(context, session, biz, t, nav),
        const SizedBox(height: 18),
      ],
      for (final item in filteredItems)
        _menuTile(
          context,
          item.icon,
          item.title,
          item.onTap,
          trailing: item.trailing,
          isDestructive: item.isDestructive,
        ),
      const SizedBox(height: 18),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 30),
        child: Text('Billket • local-first', style: TextStyle(fontSize: 11, color: StitchColors.textTertiary)),
      ),
    ]);
  }


  Widget _buildSearchBar(BuildContext context, bool isBn, bool isHi) {
    String t(String en, String hi, String bn) {
      if (isBn) return bn;
      if (isHi) return hi;
      return en;
    }

    return Container(
      decoration: BoxDecoration(
        color: StitchColors.surfaceVariant.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: StitchColors.outline),
      ),
      child: TextField(
        controller: _searchController,
        onChanged: (val) {
          if (mounted) setState(() => _searchQuery = val);
        },
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        decoration: InputDecoration(
          hintText: t('Search settings & features...', 'सेटिंग्स व फीचर्स खोजें...', 'সেটিংস ও ফিচার খুঁজুন...'),
          hintStyle: const TextStyle(fontSize: 13.5, color: StitchColors.textTertiary),
          prefixIcon: const Icon(Icons.search_rounded, color: StitchColors.primary, size: 20),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18, color: StitchColors.textSecondary),
                  tooltip: t('Clear', 'हटाएं', 'মুছুন'),
                  onPressed: () {
                    _searchController.clear();
                    if (mounted) setState(() => _searchQuery = '');
                  },
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          isDense: true,
        ),
      ),
    );
  }

  /// One card at the top of More: who is signed in, which business, and the
  /// plan. Replaces the four separate cards (persona, business, cloud, plan).
  Widget _buildProfileHeader(
    BuildContext context,
    Session session,
    Business? biz,
    String Function(String, String, String) t,
    void Function(Widget) nav,
  ) {
    final sub = SubscriptionService.instance;
    final tier = sub.currentTier;
    final isFree = tier == SubscriptionTier.free;
    final expired = !isFree && sub.isExpired;
    final days = sub.daysRemaining;
    final user = session.currentUser.trim();
    final planText = isFree
        ? t('Free plan', 'फ्री प्लान', 'ফ্রি প্ল্যান')
        : expired
            ? t('${tier.displayName} plan ended', '${tier.displayName} प्लान समाप्त', '${tier.displayName} প্ল্যান শেষ')
            : '${tier.displayName} · ${t('$days days left', '$days दिन बाकी', '$days দিন বাকি')}';
    final planColor = expired
        ? StitchColors.error
        : isFree
            ? const Color(0xFF475569)
            : (days <= 15 ? const Color(0xFFD97706) : const Color(0xFF059669));

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [BoxShadow(color: Color(0x0F0F172A), blurRadius: 16, offset: Offset(0, 6))],
      ),
      child: Column(children: [
        // Business + person
        InkWell(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          onTap: () => showBusinessSwitcher(context).then((changed) {
            if (changed == true) _load();
          }),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 14),
            child: Row(children: [
              InitialsAvatar(biz?.name ?? 'My Business', size: 54),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(biz?.name ?? 'My Business',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Color(0xFF0F172A))),
                  const SizedBox(height: 3),
                  Row(children: [
                    Flexible(
                      child: Text(user.isEmpty ? session.currentRole : user,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13.5, color: Color(0xFF475569), fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: StitchColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(session.currentRole,
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: StitchColors.primary)),
                    ),
                  ]),
                  if (biz?.gstin?.isNotEmpty == true) ...[
                    const SizedBox(height: 3),
                    Text('GSTIN ${biz!.gstin}', style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
                  ],
                ]),
              ),
              if (session.canManageBusinessSettings)
                IconButton(
                  icon: const Icon(Icons.edit_outlined, size: 20, color: Color(0xFF64748B)),
                  tooltip: 'Edit business profile',
                  onPressed: () => nav(const BusinessEditScreen()),
                ),
              const Icon(Icons.unfold_more_rounded, color: Color(0xFF94A3B8)),
            ]),
          ),
        ),
        const Divider(height: 1, color: Color(0xFFF1F5F9)),
        // Plan + staff/owner switch
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: session.isStaff ? null : () => nav(const SubscriptionPlansScreen()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Row(children: [
                    Icon(Icons.workspace_premium_rounded, size: 20, color: planColor),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(planText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: planColor)),
                    ),
                    if (!session.isStaff) ...[
                      const SizedBox(width: 6),
                      Text(
                        (isFree || expired) ? t('Upgrade', 'अपग्रेड', 'আপগ্রেড') : t('Manage', 'देखें', 'দেখুন'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: StitchColors.primary),
                      ),
                    ],
                  ]),
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => LoginScreen(isModal: true, initialStaffMode: !session.isStaff)),
              ).then((_) => _load()),
              icon: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: Text(session.isStaff
                  ? t('Owner login', 'मालिक लॉगिन', 'মালিক লগইন')
                  : t('Staff login', 'स्टाफ लॉगिन', 'স্টাফ লগইন')),
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFF475569),
                textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _menuTile(
    BuildContext context,
    IconData icon,
    String title,
    VoidCallback onTap, {
    Widget? trailing,
    bool isDestructive = false,
  }) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: StitchColors.background,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isDestructive
                      ? StitchColors.error.withValues(alpha: 0.3)
                      : StitchColors.outline,
                ),
              ),
              child: Row(children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: isDestructive
                        ? StitchColors.error.withValues(alpha: 0.1)
                        : StitchColors.primaryContainer,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    icon,
                    size: 20,
                    color: isDestructive ? StitchColors.error : StitchColors.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: isDestructive ? StitchColors.error : null,
                    ),
                  ),
                ),
                if (trailing != null) trailing,
                Icon(
                  Icons.chevron_right_rounded,
                  color: isDestructive
                      ? StitchColors.error.withValues(alpha: 0.6)
                      : StitchColors.textTertiary,
                ),
              ]),
            ),
          ),
        ),
      );

  void _pinSettings(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => PinSettingsDialog(
        onChanged: (message) {
          if (context.mounted) showAppMessage(context, message);
        },
      ),
    );
  }

  void _languageSelector(BuildContext context, Session session) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 10),
              child: Text('Choose Language / ভাষা বেছে নিন / भाषा चुनें',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            ListTile(
              leading: const Icon(Icons.language_rounded, color: StitchColors.primary),
              title: const Text('English', style: TextStyle(fontWeight: FontWeight.w600)),
              trailing: session.localeCode == 'en'
                  ? const Icon(Icons.check_circle_rounded, color: StitchColors.success)
                  : null,
              onTap: () {
                session.setLocale('en');
                Navigator.pop(ctx);
                showAppMessage(context, 'Language set to English');
              },
            ),
            ListTile(
              leading: const Icon(Icons.translate_rounded, color: StitchColors.primary),
              title: const Text('हिन्दी (Hindi)', style: TextStyle(fontWeight: FontWeight.w600)),
              trailing: session.localeCode == 'hi'
                  ? const Icon(Icons.check_circle_rounded, color: StitchColors.success)
                  : null,
              onTap: () {
                session.setLocale('hi');
                Navigator.pop(ctx);
                showAppMessage(context, 'भाषा हिन्दी सेट की गई');
              },
            ),
            ListTile(
              leading: const Icon(Icons.translate_rounded, color: StitchColors.primary),
              title: const Text('বাংলা (Bengali)', style: TextStyle(fontWeight: FontWeight.w600)),
              trailing: session.localeCode == 'bn'
                  ? const Icon(Icons.check_circle_rounded, color: StitchColors.success)
                  : null,
              onTap: () {
                session.setLocale('bn');
                Navigator.pop(ctx);
                showAppMessage(context, 'ভাষা বাংলা সেট করা হয়েছে');
              },
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  void _showCloudAccountDetails(BuildContext context, Session session) {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2))),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: const BoxDecoration(color: Color(0xFFDCFCE7), shape: BoxShape.circle),
                    child: const Icon(Icons.cloud_done_rounded, color: Color(0xFF16A34A), size: 24),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(session.cloudName ?? 'Cloud Account', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                        Text(session.cloudEmail ?? '', style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.sync_rounded, color: StitchColors.primary),
                title: const Text('Trigger On-Demand Sync', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                subtitle: const Text('Push local changes and pull remote updates'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await SyncEngine.instance.syncNow(force: true);
                  if (context.mounted) {
                    final sync = SyncEngine.instance;
                    if (sync.lastError != null) {
                      showAppMessage(context, 'Sync error: ${sync.lastError}', error: true);
                    } else {
                      final summary = sync.lastSyncResultSummary ?? 'Up to date';
                      showAppMessage(context, 'Cloud sync complete: $summary');
                    }
                  }
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.report_problem_outlined, color: StitchColors.primary),
                title: Text('Problems (${ErrorReporter.instance.problems.length})',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                subtitle: const Text('Saves, syncs or connections that failed on this phone'),
                onTap: () {
                  Navigator.pop(ctx);
                  _showProblems(context);
                },
              ),
              if (session.canManageBusinessSettings) ...[
                const Divider(height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.logout_rounded, color: StitchColors.error),
                  title: const Text('Disconnect Cloud Account', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: StitchColors.error)),
                  subtitle: const Text('Local SQLite billing and records stay completely safe on device'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await session.unlinkCloudSession();
                    if (context.mounted) {
                      showAppMessage(context, 'Cloud account disconnected');
                    }
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_forever_rounded, color: StitchColors.error),
                  title: const Text('Delete Account & Data', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: StitchColors.error)),
                  subtitle: const Text('Permanently erase account, cloud database, and local records'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _confirmDeleteAccount(context, session);
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _confirmDeleteAccount(BuildContext context, Session session) {
    final isBn = session.localeCode == 'bn';
    final isHi = session.localeCode == 'hi';
    String t(String en, String hi, String bn) {
      if (isBn) return bn;
      if (isHi) return hi;
      return en;
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        icon: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: StitchColors.error.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.warning_amber_rounded, color: StitchColors.error, size: 30),
        ),
        title: Text(
          t('Delete Account & All Data?', 'क्या आप खाता व समस्त डेटा हटाना चाहते हैं?', 'অ্যাকাউন্ট এবং সমস্ত ডাটা মুছবেন?'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          textAlign: TextAlign.center,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t(
                'This action is permanent and cannot be undone. All your business records, invoices, customer and supplier lists, inventory items, and cloud backups will be permanently deleted from both this device and our servers.',
                'यह कार्रवाई स्थायी है और इसे वापस नहीं लिया जा सकता। आपके सभी बिल, ग्राहक व सप्लायर सूची, उत्पाद स्टॉक और क्लाउड बैकअप इस डिवाइस और सर्वर दोनों से हमेशा के लिए हटा दिए जाएंगे।',
                'এই ক্রিয়াটি স্থায়ী এবং পূর্বাবস্থায় ফিরিয়ে আনা যাবে না। আপনার সমস্ত ইনভয়েস, কাস্টমার ও সাপ্লায়ার তালিকা, পণ্য এবং ক্লাউড ব্যাকআপ এই ডিভাইস ও সার্ভার উভয় থেকেই চিরতরে মুছে ফেলা হবে।',
              ),
              style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: StitchColors.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: StitchColors.error.withValues(alpha: 0.2)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline_rounded, size: 18, color: StitchColors.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      t('Complies with Google Account Deletion Policy.', 'गूगल खाता हटाने की नीति के अनुरूप।', 'গুগল অ্যাকাউন্ট মোছার নীতি মেনে চলে।'),
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: StitchColors.error),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text(t('Cancel', 'रद्द करें', 'বাতিল করুন')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StitchColors.error,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              Navigator.pop(dialogCtx);

              // Second check: the business name must be typed exactly.
              final bizId = session.businessId;
              final biz = bizId == null ? null : await Repository.instance.getBusiness(bizId);
              if (!context.mounted) return;
              if (biz != null && biz.name.trim().isNotEmpty) {
                final confirmed = await confirmByTypingBusinessName(
                  context,
                  businessName: biz.name.trim(),
                  title: 'Delete account permanently?',
                  message: 'Your account, all businesses and all their bills, customers, items and '
                      'backups will be erased from this phone and the cloud. This cannot be undone.',
                  actionLabel: 'Delete account',
                );
                if (!confirmed || !context.mounted) return;
              }

              // Show loading overlay
              showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => PopScope(
                  canPop: false,
                  child: Center(
                    child: Card(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(color: StitchColors.error),
                            const SizedBox(height: 16),
                            Text(
                              t('Deleting account and data...', 'खाता और डेटा हटाया जा रहा है...', 'অ্যাকাউন্ট ও ডাটা মোছা হচ্ছে...'),
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );

              try {
                await session.deleteEntireAccount();
              } catch (e) {
                ErrorReporter.report(e, where: 'Delete account', message: 'Could not delete everything: $e', show: true);
              }

              if (!context.mounted) return;
              Navigator.of(context, rootNavigator: true).pop();

              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const AuthFlow()),
                (route) => false,
              );

              showAppMessage(
                context,
                t('Your account and all associated data have been permanently deleted.', 'आपका खाता और समस्त डेटा सफलतापूर्वक हटा दिया गया है।', 'আপনার অ্যাকাউন্ট এবং সমস্ত ডাটা সফলভাবে মুছে ফেলা হয়েছে।'),
              );
            },
            child: Text(t('Delete Permanently', 'स्थायी रूप से हटाएं', 'চিরতরে মুছুন')),
          ),
        ],
      ),
    );
  }

}

class BackupExportScreen extends StatefulWidget {
  const BackupExportScreen({super.key});
  @override
  State<BackupExportScreen> createState() => _BackupExportScreenState();
}

class PinSettingsDialog extends StatefulWidget {
  const PinSettingsDialog({super.key, required this.onChanged});
  final ValueChanged<String> onChanged;
  @override
  State<PinSettingsDialog> createState() => _PinSettingsDialogState();
}

final _digits = [FilteringTextInputFormatter.digitsOnly];

class _PinSettingsDialogState extends State<PinSettingsDialog> {
  final _current = TextEditingController();
  final _pin = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void dispose() {
    _current.dispose();
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }

  /// Wrong "current PIN" entries here count toward the same 3-tries /
  /// 30-minute lock as the unlock screen.
  Future<bool> _currentPinOk(Session session) async {
    final locked = await LoginGuard.lockedFor('app_pin');
    if (!mounted) return false;
    if (locked != null) {
      showAppMessage(context, LoginGuard.lockedMessage(locked), error: true);
      return false;
    }
    if (session.verifyPin(_current.text.trim())) {
      await LoginGuard.recordSuccess('app_pin');
      return true;
    }
    final left = await LoginGuard.recordFailure('app_pin');
    if (mounted) showAppMessage(context, LoginGuard.wrongMessage('Current PIN', left), error: true);
    return false;
  }

  Future<void> _shareLock(Session session) async {
    final bizId = session.businessId;
    if (bizId == null || session.isStaff) return;
    try {
      await Repository.instance.shareAppLock(bizId, session.pinHash);
    } catch (e) { ErrorReporter.report(e, where: 'App lock: share with staff'); }
  }

  Future<void> _save() async {
    final session = context.read<Session>();
    if (session.hasPin && !await _currentPinOk(session)) return;
    if (!mounted) return;
    final pin = _pin.text.trim();
    if (pin.length != 4) {
      showAppMessage(context, 'PIN must be exactly 4 digits', error: true);
      return;
    }
    if (pin != _confirm.text.trim()) {
      showAppMessage(context, 'PINs do not match', error: true);
      return;
    }
    await session.setPin(pin);
    await _shareLock(session);
    if (mounted) Navigator.of(context).pop();
    widget.onChanged('App lock PIN saved');
  }

  void _remove() async {
    final session = context.read<Session>();
    if (!await _currentPinOk(session)) return;
    await session.updatePin(null);
    await _shareLock(session);
    if (mounted) Navigator.of(context).pop();
    widget.onChanged('App lock disabled');
  }

  @override
  Widget build(BuildContext context) {
    final hasPin = context.watch<Session>().hasPin;
    return AlertDialog(
      title: const Text('App lock (PIN)'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (hasPin) ...[
            TextField(
              controller: _current,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 4,
              inputFormatters: _digits,
              decoration: inputDecoration('Current PIN'),
            ),
            const SizedBox(height: 8),
          ],
          TextField(
            controller: _pin,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            inputFormatters: _digits,
            decoration: inputDecoration(hasPin ? 'New PIN' : 'PIN (4 digits)'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirm,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            inputFormatters: _digits,
            decoration: inputDecoration('Confirm PIN'),
          ),
        ]),
      ),
      actions: [
        if (hasPin)
          TextButton(
            onPressed: _remove,
            child: const Text('Remove PIN', style: TextStyle(color: StitchColors.error)),
          ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

class _BackupExportScreenState extends State<BackupExportScreen> {
  bool exporting = false;
  bool exportingJson = false;

  Future<void> _export() async {
    setState(() => exporting = true);
    try {
      final file = await AppDatabase.instance.databaseFile();
      if (file.existsSync()) {
        final temp = await AppDatabase.instance.tempExportFile();
        await temp.writeAsBytes(await file.readAsBytes());
        await Share.shareXFiles(
          [XFile(temp.path, mimeType: 'application/octet-stream', name: 'ledger_pilot_backup.db')],
          subject: 'Billket backup',
          text: 'Your Billket data backup. Keep it safe.',
        );
      } else {
        if (mounted) showAppMessage(context, 'Database file not found yet.', error: true);
      }
    } catch (e) {
      if (mounted) showAppMessage(context, 'Export failed: $e', error: true);
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  Future<void> _exportJsonArchive() async {
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;

    setState(() => exportingJson = true);
    try {
      final db = await AppDatabase.instance.database;
      final customers = await db.query('customers', where: 'business_id = ?', whereArgs: [businessId]);
      final products = await db.query('products', where: 'business_id = ?', whereArgs: [businessId]);
      final invoices = await db.query('invoices', where: 'business_id = ?', whereArgs: [businessId]);
      final payments = await db.query('payments', where: 'business_id = ?', whereArgs: [businessId]);
      final bankAccounts = await db.query('bank_accounts', where: 'business_id = ?', whereArgs: [businessId]);

      final archive = {
        'exportDate': DateTime.now().toIso8601String(),
        'app': 'Billket',
        'businessId': businessId,
        'customers': customers,
        'products': products,
        'invoices': invoices,
        'payments': payments,
        'bankAccounts': bankAccounts,
      };

      final jsonStr = const JsonEncoder.withIndent('  ').convert(archive);
      final temp = await AppDatabase.instance.tempExportFile();
      final jsonFile = File('${temp.parent.path}/billket_business_archive.json');
      await jsonFile.writeAsString(jsonStr);

      await Share.shareXFiles(
        [XFile(jsonFile.path, mimeType: 'application/json', name: 'billket_business_archive.json')],
        subject: 'Billket Complete Business JSON Export',
        text: 'Complete structured business records archive from Billket.',
      );
    } catch (e) {
      if (mounted) showAppMessage(context, 'JSON export failed: $e', error: true);
    } finally {
      if (mounted) setState(() => exportingJson = false);
    }
  }

  Future<void> _confirmDeleteBusinessAccount() async {
    final session = context.read<Session>();
    final businessId = session.businessId;
    if (businessId == null) return;
    if (session.role != UserRole.owner) {
      await showNoPermission(context, StaffPermission.settings);
      return;
    }
    final biz = await Repository.instance.getBusiness(businessId);
    if (!mounted || biz == null) return;

    final confirmed = await confirmByTypingBusinessName(
      context,
      businessName: biz.name.trim(),
      title: 'Delete business & wipe data?',
      message: 'This permanently deletes all invoices, customers, products, ledger entries and '
          'audit records of this business. This cannot be undone.',
      actionLabel: 'Delete data',
    );
    if (!confirmed || !mounted) return;
    try {
      await session.deleteBusinessData(businessId);
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        showAppMessage(context, 'Business data wiped cleanly');
      }
    } catch (e) {
      if (mounted) {
        showAppMessage(context, 'Failed to wipe business data: $e', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Backup & export')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: const Color(0xFF5B4DBC).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.cloud_sync_rounded, color: Color(0xFF5B4DBC), size: 22),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Cloud Backup & Disaster Recovery', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      Text('Encrypted backups of your data', style: TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                    ],
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              const Text(
                'Point-in-time snapshots protect your ledger against device loss or damage. Restore in 1-tap on any new phone.',
                style: TextStyle(fontSize: 13, color: StitchColors.textSecondary, height: 1.35),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: StitchColors.primary,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                  label: const Text('Open Cloud Backup Vault'),
                  onPressed: () {
                    // Everyone can open it: a customer whose plan ended can still see and
                    // restore their own backups. Making a new backup needs Starter or above.
                    CloudBackupSheet.show(context);
                  },
                ),
              ),
            ]),
          ),
          const SizedBox(height: 14),
          AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Row(children: [
                Icon(Icons.storage_rounded, color: StitchColors.primary),
                SizedBox(width: 10),
                Text('Local database backup', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              ]),
              const SizedBox(height: 8),
              const Text('Your data lives on this device in ledger_pilot.db. Export a copy to share or archive it.',
                  style: TextStyle(fontSize: 13, color: StitchColors.textSecondary)),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: AsyncButton(
                  loading: exporting,
                  icon: Icons.ios_share_rounded,
                  label: 'Export database (.db) file',
                  onPressed: _export,
                ),
              ),
            ]),
          ),
          const SizedBox(height: 14),
          AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Row(children: [
                Icon(Icons.data_object_rounded, color: StitchColors.primary),
                SizedBox(width: 10),
                Text('JSON Data Archive (Portability)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              ]),
              const SizedBox(height: 8),
              const Text('Export structured customer, invoice, and catalog records in machine-readable JSON format for audit or migration.',
                  style: TextStyle(fontSize: 13, color: StitchColors.textSecondary)),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: AsyncButton(
                  loading: exportingJson,
                  icon: Icons.file_download_outlined,
                  label: 'Export structured JSON archive',
                  onPressed: _exportJsonArchive,
                ),
              ),
            ]),
          ),
          const SizedBox(height: 24),
          AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Row(children: [
                Icon(Icons.delete_forever_rounded, color: StitchColors.error),
                SizedBox(width: 10),
                Text('Compliance & Account Erasure', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: StitchColors.error)),
              ]),
              const SizedBox(height: 8),
              const Text('Permanently erase all business records and transaction ledgers stored on this device.',
                  style: TextStyle(fontSize: 13, color: StitchColors.textSecondary)),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: StitchColors.error,
                    side: const BorderSide(color: StitchColors.error),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Delete Business & Clear Data'),
                  onPressed: _confirmDeleteBusinessAccount,
                ),
              ),
            ]),
          ),
        ]),
      );
}

void _showProblems(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: AnimatedBuilder(
          animation: ErrorReporter.instance,
          builder: (ctx, _) {
            final list = ErrorReporter.instance.problems;
            return Column(
              children: [
                ListTile(
                  title: const Text('Problems on this phone', style: TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: const Text('Newest first. Your bills stay saved on this phone and sync is retried automatically.'),
                  trailing: list.isEmpty
                      ? null
                      : TextButton(onPressed: () => ErrorReporter.instance.clear(), child: const Text('Clear')),
                ),
                const Divider(height: 1),
                Expanded(
                  child: list.isEmpty
                      ? const Center(child: Text('No problems recorded.'))
                      : ListView.separated(
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final p = list[i];
                            final t = p.at;
                            String two(int n) => n.toString().padLeft(2, '0');
                            return ListTile(
                              dense: true,
                              title: Text(p.where, style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text('${p.message}\n${two(t.day)}/${two(t.month)} ${two(t.hour)}:${two(t.minute)}'),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}


/// Billket support phone (calls and WhatsApp).
const String kSupportPhone = '6009078127';

void _contactUs(BuildContext context) {
  Future<void> open(Uri uri) async {
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) throw Exception('No app can open this');
    } catch (e) {
      ErrorReporter.report(e, where: 'Contact us',
          message: 'Could not open the app. Please call $kSupportPhone from your phone.', show: true);
    }
  }

  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Need help?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            const Text('Facing a problem with Billket? Call or WhatsApp our support team.',
                style: TextStyle(fontSize: 13, color: Color(0xFF64748B))),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.call_rounded, color: StitchColors.primary),
              title: const Text('Call support', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('+91 $kSupportPhone'),
              onTap: () {
                Navigator.pop(ctx);
                open(Uri.parse('tel:+91$kSupportPhone'));
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.chat_rounded, color: Color(0xFF16A34A)),
              title: const Text('WhatsApp support', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Send a message or screenshot'),
              onTap: () {
                Navigator.pop(ctx);
                open(Uri.parse('https://wa.me/91$kSupportPhone?text=${Uri.encodeComponent('Hi Billket support, I need help with: ')}'));
              },
            ),
          ],
        ),
      ),
    ),
  );
}
