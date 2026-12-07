import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../data/app_database.dart';
import 'api_client.dart';
import 'error_reporter.dart';
import 'secure_store.dart';

enum SubscriptionTier {
  free,
  starter,
  silver,
  gold,
  businessPro;

  String get key {
    switch (this) {
      case SubscriptionTier.free:
        return 'free';
      case SubscriptionTier.starter:
        return 'starter';
      case SubscriptionTier.silver:
        return 'silver';
      case SubscriptionTier.gold:
        return 'gold';
      case SubscriptionTier.businessPro:
        return 'business_pro';
    }
  }

  String get displayName {
    switch (this) {
      case SubscriptionTier.free:
        return 'Free Plan';
      case SubscriptionTier.starter:
        return 'Starter';
      case SubscriptionTier.silver:
        return 'Silver';
      case SubscriptionTier.gold:
        return 'Gold';
      case SubscriptionTier.businessPro:
        return 'Business Pro';
    }
  }

  int get annualPriceInInr {
    switch (this) {
      case SubscriptionTier.free:
        return 0;
      case SubscriptionTier.starter:
        return 799;
      case SubscriptionTier.silver:
        return 1699;
      case SubscriptionTier.gold:
        return 2999;
      case SubscriptionTier.businessPro:
        return 4999;
    }
  }

  int get amountInPaise => annualPriceInInr * 100;

  String? get badge {
    switch (this) {
      case SubscriptionTier.silver:
        return 'MOST POPULAR';
      case SubscriptionTier.gold:
        return 'BEST VALUE';
      case SubscriptionTier.businessPro:
        return 'ENTERPRISE';
      default:
        return null;
    }
  }

  static SubscriptionTier fromString(String? val) {
    if (val == null) return SubscriptionTier.free;
    final clean = val.toLowerCase().replaceAll('-', '_').trim();
    if (clean == 'starter') return SubscriptionTier.starter;
    if (clean == 'silver') return SubscriptionTier.silver;
    if (clean == 'gold') return SubscriptionTier.gold;
    if (clean == 'business_pro' || clean == 'businesspro' || clean == 'pro') {
      return SubscriptionTier.businessPro;
    }
    return SubscriptionTier.free;
  }
}

class PlanLimits {
  const PlanLimits({
    required this.salesInvoices,
    required this.purchases,
    required this.customers,
    required this.suppliers,
    required this.items,
    required this.companies,
    required this.staffUsers,
    required this.eWayBillsPerMonth,
    required this.whatsAppInvoicesPerMonth,
  });

  final int salesInvoices; // -1 = Unlimited
  final int purchases;
  final int customers;
  final int suppliers;
  final int items;
  final int companies;
  final int staffUsers;
  final int eWayBillsPerMonth;
  final int whatsAppInvoicesPerMonth;

  bool get isSalesUnlimited => salesInvoices == -1;
  bool get isPurchasesUnlimited => purchases == -1;
  bool get isCustomersUnlimited => customers == -1;
  bool get isSuppliersUnlimited => suppliers == -1;
  bool get isItemsUnlimited => items == -1;
  bool get isStaffUnlimited => staffUsers == -1;
  bool get isEWayUnlimited => eWayBillsPerMonth == -1;
}

/// GST lookups included in the Free plan.
const int kFreeGstLookupLimit = 5;

class SubscriptionService extends ChangeNotifier {
  SubscriptionService._();
  static final SubscriptionService instance = SubscriptionService._();

  SubscriptionTier _currentTier = SubscriptionTier.free;
  DateTime? _expiresAt;
  String _status = 'active';
  bool _initialized = false;

  SubscriptionTier get currentTier => _currentTier;
  DateTime? get expiresAt => _expiresAt;
  String get status => _status;
  bool get isInitialized => _initialized;

  bool _forceQuotaChecks = false;

  /// Plan quotas (bills, purchases, parties, items, staff) are enforced in the
  /// data layer once the plan is known. Tests can switch the check on.
  bool get enforcesQuotas => _initialized || _forceQuotaChecks;

  @visibleForTesting
  void debugForceQuotaChecks(bool on) => _forceQuotaChecks = on;

  /// GST number lookups (fetching a customer's / supplier's details from the
  /// GST portal): 5 different numbers on the Free plan, unlimited otherwise.
  int get gstLookupLimit =>
      (_currentTier == SubscriptionTier.free || isExpired) ? kFreeGstLookupLimit : -1;

  bool get isExpired {
    if (_currentTier == SubscriptionTier.free) return false;
    if (_expiresAt == null) return false;
    return DateTime.now().isAfter(_expiresAt!);
  }

  int get daysRemaining {
    if (_expiresAt == null) return 0;
    final diff = _expiresAt!.difference(DateTime.now()).inDays;
    return diff > 0 ? diff : 0;
  }

  /// Canonical Plan Limits Matrix (exact match to official spec)
  PlanLimits get limits {
    switch (_currentTier) {
      case SubscriptionTier.free:
        return const PlanLimits(
          salesInvoices: 10,
          purchases: 10,
          customers: 50,
          suppliers: 50,
          items: 100,
          companies: 1,
          staffUsers: 1,
          eWayBillsPerMonth: 0,
          whatsAppInvoicesPerMonth: 20,
        );
      case SubscriptionTier.starter:
        return const PlanLimits(
          salesInvoices: -1,
          purchases: -1,
          customers: 500,
          suppliers: 500,
          items: 1000,
          companies: 1,
          staffUsers: 1,
          eWayBillsPerMonth: 0,
          whatsAppInvoicesPerMonth: 500,
        );
      case SubscriptionTier.silver:
        return const PlanLimits(
          salesInvoices: -1,
          purchases: -1,
          customers: 2500,
          suppliers: 2500,
          items: 5000,
          companies: 2,
          staffUsers: 2,
          eWayBillsPerMonth: 10,
          whatsAppInvoicesPerMonth: -1,
        );
      case SubscriptionTier.gold:
        return const PlanLimits(
          salesInvoices: -1,
          purchases: -1,
          customers: 10000,
          suppliers: 10000,
          items: 25000,
          companies: 5,
          staffUsers: 5,
          eWayBillsPerMonth: -1,
          whatsAppInvoicesPerMonth: -1,
        );
      case SubscriptionTier.businessPro:
        return const PlanLimits(
          salesInvoices: -1,
          purchases: -1,
          customers: -1,
          suppliers: -1,
          items: -1,
          companies: 10,
          staffUsers: -1,
          eWayBillsPerMonth: -1,
          whatsAppInvoicesPerMonth: -1,
        );
    }
  }

  // Feature Gating Checks
  bool canCreateSalesInvoice(int currentCount) {
    if (isExpired) return currentCount < 10;
    if (limits.isSalesUnlimited) return true;
    return currentCount < limits.salesInvoices;
  }

  bool canCreatePurchase(int currentCount) {
    if (isExpired) return currentCount < 10;
    if (limits.isPurchasesUnlimited) return true;
    return currentCount < limits.purchases;
  }

  bool canAddCustomer(int currentCount) {
    if (isExpired) return currentCount < 50;
    if (limits.isCustomersUnlimited) return true;
    return currentCount < limits.customers;
  }

  bool canAddSupplier(int currentCount) {
    if (isExpired) return currentCount < 50;
    if (limits.isSuppliersUnlimited) return true;
    return currentCount < limits.suppliers;
  }

  bool canAddItem(int currentCount) {
    if (isExpired) return currentCount < 100;
    if (limits.isItemsUnlimited) return true;
    return currentCount < limits.items;
  }

  bool canAddCompany(int currentCount) {
    return currentCount < limits.companies;
  }

  bool canAddStaffUser(int currentCount) {
    if (limits.isStaffUnlimited) return true;
    return currentCount < limits.staffUsers;
  }

  // Advanced Document & Management Gates
  bool get canAccessReturns =>
      !isExpired && _currentTier != SubscriptionTier.free;

  bool get canAccessEstimates =>
      !isExpired && _currentTier != SubscriptionTier.free;

  bool get canAccessSalesOrders =>
      !isExpired &&
      (_currentTier == SubscriptionTier.silver ||
          _currentTier == SubscriptionTier.gold ||
          _currentTier == SubscriptionTier.businessPro);

  bool get canAccessPurchaseOrders => canAccessSalesOrders;

  bool get canAccessDeliveryChallans => canAccessSalesOrders;

  bool get canAccessBarcode => canAccessSalesOrders;

  bool get canAccessLowStockAlert => canAccessSalesOrders;

  bool get canAccessStockTransfer => canAccessSalesOrders;

  bool get isBusinessPro =>
      !isExpired && _currentTier == SubscriptionTier.businessPro;

  bool get canAccessEInvoice => canAccessSalesOrders;

  bool get canAccessEWayBill => canAccessSalesOrders;

  bool get canAccessBankManagement => canAccessSalesOrders;

  bool get canAccessTallyExport => canAccessSalesOrders;

  bool get canAccessMultiDeviceSync => canAccessSalesOrders;

  bool get canAccessInvoiceSettings => canAccessSalesOrders;

  bool get canAccessAccountingModule =>
      !isExpired &&
      (_currentTier == SubscriptionTier.gold ||
          _currentTier == SubscriptionTier.businessPro);

  bool get canAccessNearExpiryAlert =>
      !isExpired &&
      (_currentTier == SubscriptionTier.gold ||
          _currentTier == SubscriptionTier.businessPro);

  bool get canAccessAuditTrail => canAccessSalesOrders;

  bool get canAccessBalanceSheet => canAccessAccountingModule;

  bool get canAccessPartyWisePL => canAccessAccountingModule;

  bool get canAccessCustomerLoyalty =>
      !isExpired && _currentTier == SubscriptionTier.businessPro;

  /// Billket on a computer or in a browser: Silver and higher
  /// (Free and Starter use the phone app).
  bool get canAccessDesktop =>
      !isExpired &&
      (_currentTier == SubscriptionTier.silver ||
          _currentTier == SubscriptionTier.gold ||
          _currentTier == SubscriptionTier.businessPro);

  bool get canExportExcel =>
      !isExpired && _currentTier != SubscriptionTier.free;

  bool get canAccessMultiplePricing =>
      !isExpired && _currentTier != SubscriptionTier.free;

  bool get canAccessPaymentReminder => canAccessSalesOrders;

  bool get canAccessPLReport =>
      !isExpired && _currentTier != SubscriptionTier.free;

  bool get canAccessBackup =>
      !isExpired && _currentTier != SubscriptionTier.free;

  bool get canAccessAutomaticBackup =>
      !isExpired &&
      (_currentTier == SubscriptionTier.silver ||
          _currentTier == SubscriptionTier.gold ||
          _currentTier == SubscriptionTier.businessPro);

  static const _kPrefTier = 'subscription.tier';
  static const _kPrefExpiresAt = 'subscription.expires_at';
  static const _kPrefStatus = 'subscription.status';

  /// Resets in-memory and persisted subscription state back to the Free plan.
  /// Called upon user logout or store deletion so no pro status leaks to new accounts.
  Future<void> reset() async {
    _currentTier = SubscriptionTier.free;
    _expiresAt = null;
    _status = 'active';
    _initialized = true;
    try {
      await SecureStore.instance.delete(_kPrefTier);
      await SecureStore.instance.delete(_kPrefExpiresAt);
      await SecureStore.instance.delete(_kPrefStatus);
    } catch (e) {
      debugPrint('[SubscriptionService] reset error: $e');
    }
    notifyListeners();
  }

  static String _planKey(int businessId) => 'plan.$businessId';

  Future<({String? tier, String? expires, String? status})> _trustedPlan(
      int businessId, String? dbTier, String? dbExpires, String? dbStatus) async {
    final raw = SecureStore.instance.read(_planKey(businessId));
    if (raw != null) {
      try {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        return (tier: m['tier'] as String?, expires: m['expires'] as String?, status: m['status'] as String?);
      } catch (e) {
        ErrorReporter.report(e, where: 'Plan: read saved plan');
      }
    }
    // First start on this version: take over what the database had.
    await _saveTrustedPlan(businessId, dbTier ?? 'free', dbExpires, dbStatus);
    return (tier: dbTier, expires: dbExpires, status: dbStatus);
  }

  Future<void> _saveTrustedPlan(int businessId, String tier, String? expires, String? status) =>
      SecureStore.instance.write(
          _planKey(businessId), jsonEncode({'tier': tier, 'expires': expires, 'status': status}));

  /// Initializes subscription state strictly for the given business.
  /// If businessId is null or the business record is on 'free', resets cleanly to SubscriptionTier.free.
  Future<void> init({int? businessId}) async {
    try {

      if (businessId != null) {
        final db = await AppDatabase.instance.database;
        final rows = await db.query(
          'businesses',
          // Reads the whole row: naming a column that does not exist (it used to
          // ask for 'phone'; the column is business_phone) made this query fail
          // on every device, so paid plans fell back to Free after a restart.
          where: 'id = ?',
          whereArgs: [businessId],
        );
        if (rows.isNotEmpty) {
          final r = rows.first;
          final dbTier = r['subscription_tier'] as String?;
          final dbExpires = r['subscription_expires_at'] as String?;
          final dbStatus = r['subscription_status'] as String?;
          final phone = r['business_phone'] as String?;
          final email = r['email'] as String?;

          final isReviewer = phone == '9999999999' ||
              email == 'playstore.test@billapp.in';

          // The encrypted per-business record is what the app trusts. The
          // database column is only read once, to create that record when
          // updating from a version that kept the plan there; after that,
          // editing the database cannot change the plan.
          final trusted = await _trustedPlan(businessId, dbTier, dbExpires, dbStatus);
          var parsedTier = (trusted.tier != null && trusted.tier!.isNotEmpty)
              ? SubscriptionTier.fromString(trusted.tier!)
              : SubscriptionTier.free;
          var parsedExpires = (trusted.expires != null && trusted.expires!.isNotEmpty)
              ? DateTime.tryParse(trusted.expires!)
              : null;

          // Non-reviewer accounts with no valid future expiry date strictly normalize to Free tier
          if (parsedTier != SubscriptionTier.free && !isReviewer) {
            if (parsedExpires == null || parsedExpires.isBefore(DateTime.now())) {
              parsedTier = SubscriptionTier.free;
              parsedExpires = null;
              try {
                await db.update(
                  'businesses',
                  {
                    'subscription_tier': 'free',
                    'subscription_expires_at': null,
                  },
                  where: 'id = ?',
                  whereArgs: [businessId],
                );
              } catch (e) { ErrorReporter.report(e, where: 'Plan: mark expired'); }
              await _saveTrustedPlan(businessId, 'free', null, dbStatus);
            }
          }

          _currentTier = parsedTier;
          _expiresAt = parsedExpires;
          _status = (trusted.status != null && trusted.status!.isNotEmpty) ? trusted.status! : 'active';

          // Sync prefs with the active business
          await SecureStore.instance.write(_kPrefTier, _currentTier.key);
          if (_expiresAt != null) {
            await SecureStore.instance.write(_kPrefExpiresAt, _expiresAt!.toIso8601String());
          } else {
            await SecureStore.instance.delete(_kPrefExpiresAt);
          }
          await SecureStore.instance.write(_kPrefStatus, _status);

          _initialized = true;
          notifyListeners();
          return;
        }
      }

      // Default strictly to Free tier for new self-registered users and unconfigured states
      _currentTier = SubscriptionTier.free;
      _expiresAt = null;
      _status = 'active';
      await SecureStore.instance.delete(_kPrefTier);
      await SecureStore.instance.delete(_kPrefExpiresAt);
      await SecureStore.instance.delete(_kPrefStatus);

      _initialized = true;
      notifyListeners();
    } catch (e) {
      debugPrint('[SubscriptionService] init error: $e');
    }
  }

  /// Sets subscription tier and persists both locally and in SQLite
  Future<void> setSubscription({
    required SubscriptionTier tier,
    required DateTime expiresAt,
    String status = 'active',
    int? businessId,
  }) async {
    _currentTier = tier;
    _expiresAt = expiresAt;
    _status = status;

    try {
      await SecureStore.instance.write(_kPrefTier, tier.key);
      await SecureStore.instance.write(_kPrefExpiresAt, expiresAt.toIso8601String());
      await SecureStore.instance.write(_kPrefStatus, status);

      if (businessId != null) {
        await _saveTrustedPlan(businessId, tier.key, expiresAt.toIso8601String(), status);
        final db = await AppDatabase.instance.database;
        await db.update(
          'businesses',
          {
            'subscription_tier': tier.key,
            'subscription_status': status,
            'subscription_expires_at': expiresAt.toIso8601String(),
          },
          where: 'id = ?',
          whereArgs: [businessId],
        );
      }
    } catch (e) {
      debugPrint('[SubscriptionService] persistence error: $e');
    }

    notifyListeners();
  }

  /// Synchronizes subscription status with remote backend server
  Future<void> syncWithServer({
    required String cloudBusinessId,
    required String token,
    int? localBusinessId,
    String? phone,
    String? email,
  }) async {
    try {
      final res = await ApiClient.instance.get(
        '/api/v1/subscription/status/$cloudBusinessId',
        token: token,
      );

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final tierStr = data['tier'] as String?;
        final expiresStr = data['expiresAt'] as String?;
        final statusStr = data['status'] as String? ?? 'active';

        if (tierStr != null) {
          var tier = SubscriptionTier.fromString(tierStr);
          final isReviewer = phone == '9999999999' || email == 'playstore.test@billapp.in';

          DateTime? expires = (expiresStr != null && expiresStr.isNotEmpty)
              ? DateTime.tryParse(expiresStr)
              : null;

          // CRITICAL SECURITY ENFORCEMENT:
          // A paid tier is ONLY valid if there is an explicit future expiration date from a verified purchase,
          // OR if the account is the designated Google Play Store reviewer.
          if (tier != SubscriptionTier.free && !isReviewer) {
            if (expires == null || expires.isBefore(DateTime.now())) {
              tier = SubscriptionTier.free;
              expires = null;
            }
          }

          if (isReviewer && tier != SubscriptionTier.free && expires == null) {
            expires = DateTime.now().add(const Duration(days: 365));
          }

          await setSubscription(
            tier: tier,
            expiresAt: expires ?? DateTime.now().add(const Duration(days: 3650)),
            status: statusStr,
            businessId: localBusinessId,
          );
        }
      }
    } catch (e) {
      debugPrint('[SubscriptionService] syncWithServer error: $e');
    }
  }
}
