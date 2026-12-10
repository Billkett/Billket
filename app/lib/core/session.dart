import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/app_database.dart';
import 'api_client.dart';
import 'auth_service.dart';
import 'security_service.dart';
import 'staff_permissions.dart';
import 'subscription_service.dart';
import 'error_reporter.dart';
import 'secure_store.dart';

enum UserRole {
  owner,
  admin,
  cashier,
  salesman,
  deliveryBoy,
  accountant,
  /// A role the owner named and picked the permissions for.
  custom;

  String get label {
    switch (this) {
      case UserRole.owner:
        return 'Owner';
      case UserRole.admin:
        return 'Admin';
      case UserRole.cashier:
        return 'Cashier (Biller)';
      case UserRole.salesman:
        return 'Salesman';
      case UserRole.deliveryBoy:
        return 'Delivery Agent';
      case UserRole.accountant:
        return 'Accountant / CA';
      case UserRole.custom:
        return 'Custom role';
    }
  }

  static UserRole fromString(String? role) {
    if (role == null) return UserRole.owner;
    final r = role.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '').trim();
    if (r.contains('owner')) return UserRole.owner;
    if (r.contains('admin')) return UserRole.admin;
    if (r.contains('cashier') || r.contains('biller')) return UserRole.cashier;
    if (r.contains('salesman')) return UserRole.salesman;
    if (r.contains('delivery')) return UserRole.deliveryBoy;
    if (r.contains('accountant') || r == 'ca') return UserRole.accountant;
    if (r == 'custom' || r == 'customrole') return UserRole.custom;
    return UserRole.owner;
  }

  static UserRole fromCode(String? code) {
    if (code == null) return UserRole.owner;
    final r = code.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '').trim();
    if (r.contains('owner')) return UserRole.owner;
    if (r.contains('admin')) return UserRole.admin;
    if (r.contains('cashier') || r.contains('biller')) return UserRole.cashier;
    if (r.contains('salesman')) return UserRole.salesman;
    if (r.contains('delivery')) return UserRole.deliveryBoy;
    if (r.contains('accountant') || r == 'ca') return UserRole.accountant;
    if (r.contains('custom')) return UserRole.custom;
    return UserRole.cashier;
  }
}

class Session extends ChangeNotifier {
  SharedPreferences? _prefs;
  String? mobile;
  String? token;
  int? businessId;

  ApiClient get client {
    final c = ApiClient.instance;
    if (token != null && token!.isNotEmpty) c.setToken(token);
    if (cloudBusinessId != null && cloudBusinessId!.isNotEmpty) c.setBusinessId(cloudBusinessId);
    return c;
  }
  ApiClient get apiClient => client;
  String? get phone => mobile;
  String? get email => cloudEmail;
  String currentUser = 'Owner';
  String currentRole = 'Owner';
  String localeCode = 'en';
  bool flagSecureEnabled = false;
  bool biometricEnabled = false;
  bool _locked = true;

  /// A sign-in is restoring the account's business on this phone: other
  /// start-up steps must wait instead of creating it a second time.
  bool signingIn = false;
  /// Cloud Account profile & token
  String? cloudUserId;
  String? cloudEmail;
  String? cloudName;
  String? cloudAvatarUrl;
  String? cloudProvider;
  String? cloudBusinessId;

  bool get isCloudLinked => token != null && token!.isNotEmpty && (cloudEmail != null && cloudEmail!.isNotEmpty);
  /// API key for gstincheck.co.in — free signup at https://gstincheck.co.in
  String gstnApiKey = '';

  Locale get locale => Locale(localeCode);

  int? staffMemberId;

  /// Role code ('cashier', 'custom' ...). The label in [currentRole] can be a
  /// custom title such as "Billing Clerk", so the role is read from here.
  String? roleCode;

  /// Title shown for a custom role.
  String? roleTitle;

  /// Permissions of the signed-in staff member (null = role defaults).
  Set<StaffPermission>? _staffPermissions;

  UserRole get role =>
      roleCode != null && roleCode!.isNotEmpty ? UserRole.fromCode(roleCode) : UserRole.fromString(currentRole);

  bool get isStaff => role != UserRole.owner && role != UserRole.admin;

  /// What the signed-in person may do.
  Set<StaffPermission> get permissions => role == UserRole.owner || role == UserRole.admin
      ? StaffPermission.values.toSet()
      : (_staffPermissions ?? defaultPermissionsFor(role));

  bool has(StaffPermission p) => permissions.contains(p);

  /// "Cashier (Biller)", or the owner's own name for a custom role.
  String get roleDisplayName =>
      role == UserRole.custom && (roleTitle?.trim().isNotEmpty ?? false) ? roleTitle!.trim() : role.label;

  bool get canViewCosts => has(StaffPermission.viewCosts);

  bool get canViewPL => has(StaffPermission.financialReports);

  bool get canViewBankBalances => has(StaffPermission.banking);

  bool get canManageStaff => has(StaffPermission.staffManage);

  bool get canManageBusinessSettings => has(StaffPermission.settings);

  bool get canViewAuditTrail => has(StaffPermission.audit);

  bool get canExportTally => has(StaffPermission.exportData);

  bool get canManageInventory => has(StaffPermission.itemsManage);

  bool get canCreateSales => has(StaffPermission.salesCreate);

  bool canEditInvoice(dynamic dateOrTime, {Duration lockWindow = const Duration(minutes: 15)}) {
    if (role == UserRole.owner || role == UserRole.admin || has(StaffPermission.salesDelete)) {
      return true;
    }
    if (role == UserRole.accountant && has(StaffPermission.salesEdit)) return true;
    if (has(StaffPermission.salesEdit)) {
      DateTime? dt;
      if (dateOrTime is DateTime) {
        dt = dateOrTime;
      } else if (dateOrTime is String) {
        dt = DateTime.tryParse(dateOrTime);
      }
      if (dt == null) return false;
      return DateTime.now().difference(dt) <= lockWindow;
    }
    return false;
  }

  bool can(String action) {
    switch (action) {
      case 'view_reports':
        return has(StaffPermission.reports) || canViewPL;
      case 'view_costs':
        return canViewCosts;
      case 'view_pl':
        return canViewPL;
      case 'view_banking':
        return canViewBankBalances;
      case 'manage_staff':
        return canManageStaff;
      case 'export_tally':
        return canExportTally;
      case 'create_invoice':
        return canCreateSales;
      case 'view_products':
        return true;
      default:
        final p = StaffPermission.fromKey(action);
        if (p != null) return has(p);
        if (role == UserRole.owner || role == UserRole.admin) return true;
        return false;
    }
  }

  static const _kMobile = 'session.mobile';
  static const _kToken = 'session.token';
  static const _kBusinessId = 'session.businessId';
  static const _kPinHash = 'session.pin';
  static const _kOnboarded = 'session.onboarded';
  static const _kCurrentUser = 'session.currentUser';
  static const _kCurrentRole = 'session.currentRole';
  static const _kRoleCode = 'session.roleCode';
  static const _kRoleTitle = 'session.roleTitle';
  static const _kStaffPerms = 'session.staffPermissions';
  static const _kLocaleCode = 'session.localeCode';
  static const _kFlagSecure = 'session.flagSecure';
  static const _kBiometric = 'session.biometric';
  static const _kGstnApiKey = 'session.gstnApiKey';
  static const _kCloudUserId = 'session.cloudUserId';
  static const _kCloudEmail = 'session.cloudEmail';
  static const _kCloudName = 'session.cloudName';
  static const _kCloudAvatarUrl = 'session.cloudAvatarUrl';
  static const _kCloudProvider = 'session.cloudProvider';
  static const _kCloudBusinessId = 'session.cloudBusinessId';
  static const _kStaffId = 'session.staffId';

  bool get hasPin => (SecureStore.instance.read(_kPinHash) ?? '').isNotEmpty;

  /// Stored (hashed) app-lock PIN, shared with the owner's other phones.
  String? get pinHash => SecureStore.instance.read(_kPinHash);

  /// App lock set / changed / removed by the owner on another phone of this
  /// business. Staff phones keep their own lock (a cashier should not need the
  /// owner's PIN). Does not lock the session that is open right now.
  Future<void> applySyncedPinHash(String? hash) async {
    _prefs ??= await SharedPreferences.getInstance();
    if (isStaff) return;
    if (hash == null || hash.isEmpty) {
      await SecureStore.instance.delete(_kPinHash);
    } else {
      await SecureStore.instance.write(_kPinHash, hash);
    }
    notifyListeners();
  }
  bool get locked => _locked && hasPin;
  bool get onboarded => _prefs?.getBool(_kOnboarded) ?? false;
  bool get hasSession =>
      mobile != null && (_prefs?.getBool(_kOnboarded) ?? false);

  Future<void> load() async {
    _prefs ??= await SharedPreferences.getInstance();
    await SecureStore.instance.load(_prefs);
    mobile = _prefs!.getString(_kMobile);
    final rawToken = SecureStore.instance.read(_kToken);
    if (rawToken == null || rawToken == 'null' || rawToken == 'undefined' || rawToken.trim().isEmpty) {
      token = null;
    } else {
      token = rawToken.trim();
    }
    businessId = _prefs!.getInt(_kBusinessId);
    currentUser = _prefs!.getString(_kCurrentUser) ?? 'Owner';
    currentRole = SecureStore.instance.read(_kCurrentRole) ?? 'Owner';
    roleCode = SecureStore.instance.read(_kRoleCode);
    roleTitle = _prefs!.getString(_kRoleTitle);
    final permsJson = SecureStore.instance.read(_kStaffPerms);
    _staffPermissions = null;
    if (permsJson != null) {
      try {
        _staffPermissions = parsePermissionKeys(jsonDecode(permsJson) as List);
      } catch (e) { ErrorReporter.report(e, where: 'Sign-in: staff permissions'); }
    }
    staffMemberId = _prefs!.getInt(_kStaffId);
    localeCode = _prefs!.getString(_kLocaleCode) ?? 'en';
    flagSecureEnabled = _prefs!.getBool(_kFlagSecure) ?? false;
    biometricEnabled = _prefs!.getBool(_kBiometric) ?? false;
    gstnApiKey = SecureStore.instance.read(_kGstnApiKey) ?? '';
    cloudUserId = _prefs!.getString(_kCloudUserId);
    cloudEmail = _prefs!.getString(_kCloudEmail);
    cloudName = _prefs!.getString(_kCloudName);
    cloudAvatarUrl = _prefs!.getString(_kCloudAvatarUrl);
    cloudProvider = _prefs!.getString(_kCloudProvider);
    cloudBusinessId = _prefs!.getString(_kCloudBusinessId);

    // Sync refreshed tokens from ApiClient to Session
    ApiClient.instance.onTokenRefreshed = (newToken) {
      token = newToken;
      notifyListeners();
    };

    // The server permanently rejected the saved login (for example after its
    // signing secret changed). Without this the app stayed "signed in" while
    // every sync failed silently. Sign out the same way the Logout button
    // does, which shows the login screen. Local bills and the pending sync
    // queue are kept on the phone and upload after the user signs in again.
    ApiClient.onAuthExpired = () {
      if (_handlingAuthExpired || token == null || token!.isEmpty) return;
      _handlingAuthExpired = true;
      logout().whenComplete(() => _handlingAuthExpired = false);
    };

    if (flagSecureEnabled) {
      SecurityService.instance.setFlagSecure(true);
    }
    _locked = true; // stays locked only when a PIN exists — see `locked`
    notifyListeners();
  }

  Future<void> updateToken(String newToken) async {
    token = newToken.trim();
    notifyListeners();
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await SecureStore.instance.write(_kToken, token!);
    } catch (e) { ErrorReporter.report(e, where: 'Sign-in: save session'); }
  }

  static bool isTokenExpired(String jwtToken) {
    try {
      final parts = jwtToken.split('.');
      if (parts.length != 3) return false;
      final normalized = base64Url.normalize(parts[1]);
      final payloadStr = utf8.decode(base64Url.decode(normalized));
      final payload = jsonDecode(payloadStr);
      if (payload is Map && payload['exp'] != null) {
        final expSeconds = payload['exp'] as int;
        final expDate = DateTime.fromMillisecondsSinceEpoch(expSeconds * 1000);
        return DateTime.now().isAfter(expDate.subtract(const Duration(seconds: 30)));
      }
    } catch (e) { ErrorReporter.note(e, where: 'Sign-in: token expiry'); }
    return false;
  }

  Future<void> linkCloudSession(AuthSessionResult result) async {
    token = result.token;
    cloudUserId = result.user.id;
    cloudEmail = result.user.email;
    cloudName = result.user.displayName;
    cloudAvatarUrl = result.user.photoUrl;
    cloudProvider = result.user.provider.name;
    if (result.businessId != null && result.businessId!.isNotEmpty) {
      cloudBusinessId = result.businessId;
    }

    notifyListeners();

    try {
      _prefs ??= await SharedPreferences.getInstance();
      await SecureStore.instance.write(_kToken, result.token);
      await _prefs!.setString(_kCloudUserId, result.user.id);
      await _prefs!.setString(_kCloudEmail, result.user.email);
      await _prefs!.setString(_kCloudName, result.user.displayName);
      if (result.user.photoUrl != null) {
        await _prefs!.setString(_kCloudAvatarUrl, result.user.photoUrl!);
      }
      await _prefs!.setString(_kCloudProvider, result.user.provider.name);
      if (result.businessId != null && result.businessId!.isNotEmpty) {
        await _prefs!.setString(_kCloudBusinessId, result.businessId!);
      }
    } catch (e) { ErrorReporter.report(e, where: 'Sign-in: save cloud account'); }
  }

  Future<void> setCloudBusinessId(String id) async {
    cloudBusinessId = id;
    notifyListeners();
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs!.setString(_kCloudBusinessId, id);
    } catch (e) { ErrorReporter.report(e, where: 'Sign-in: save cloud business'); }
  }

  Future<void> unlinkCloudSession() async {
    token = null;
    cloudUserId = null;
    cloudEmail = null;
    cloudName = null;
    cloudAvatarUrl = null;
    cloudProvider = null;
    cloudBusinessId = null;

    notifyListeners();

    try {
      _prefs ??= await SharedPreferences.getInstance();
      await SecureStore.instance.delete(_kToken);
      await _prefs!.remove(_kCloudUserId);
      await _prefs!.remove(_kCloudEmail);
      await _prefs!.remove(_kCloudName);
      await _prefs!.remove(_kCloudAvatarUrl);
      await _prefs!.remove(_kCloudProvider);
      await _prefs!.remove(_kCloudBusinessId);
    } catch (e) { ErrorReporter.report(e, where: 'Sign-out: clear cloud account'); }
  }

  Future<void> setRole(UserRole newRole) async {
    // Role preview is for the owner's own phone; a signed-in staff member can
    // never switch themselves to another role.
    if (staffMemberId != null) return;
    currentRole = newRole.label;
    roleCode = newRole.name;
    roleTitle = null;
    _staffPermissions = null; // the role's defaults
    notifyListeners();
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await SecureStore.instance.write(_kCurrentRole, currentRole);
      await SecureStore.instance.write(_kRoleCode, newRole.name);
      await _prefs!.remove(_kRoleTitle);
      await SecureStore.instance.delete(_kStaffPerms);
    } catch (e) { ErrorReporter.report(e, where: 'Sign-in: save role'); }
  }

  /// Saves who is signed in and what they may do.
  Future<void> _storeRole(UserRole role, String? title, Set<StaffPermission>? perms) async {
    roleCode = role.name;
    roleTitle = title;
    _staffPermissions = perms;
    currentRole = roleDisplayName;
    _prefs ??= await SharedPreferences.getInstance();
    await SecureStore.instance.write(_kCurrentRole, currentRole);
    await SecureStore.instance.write(_kRoleCode, role.name);
    if (title != null && title.isNotEmpty) {
      await _prefs!.setString(_kRoleTitle, title);
    } else {
      await _prefs!.remove(_kRoleTitle);
    }
    if (perms != null) {
      await SecureStore.instance.write(_kStaffPerms, jsonEncode(permissionKeys(perms)));
    } else {
      await SecureStore.instance.delete(_kStaffPerms);
    }
  }

  /// The owner changed this staff member's role or permissions (on any phone).
  Future<void> applyStaffAccess({required UserRole role, String? title, Set<StaffPermission>? permissions}) async {
    await _storeRole(role, title, permissions);
    notifyListeners();
  }

  Future<void> _clearRole() async {
    roleCode = null;
    roleTitle = null;
    _staffPermissions = null;
    _prefs ??= await SharedPreferences.getInstance();
    await SecureStore.instance.delete(_kRoleCode);
    await _prefs!.remove(_kRoleTitle);
    await SecureStore.instance.delete(_kStaffPerms);
  }

  Future<void> savePhone(String value) async {
    _prefs ??= await SharedPreferences.getInstance();
    mobile = value;
    await _prefs!.setString(_kMobile, value);
    notifyListeners();
  }

  Future<void> saveAuthToken(String value) async {
    _prefs ??= await SharedPreferences.getInstance();
    token = value;
    await SecureStore.instance.write(_kToken, value);
    notifyListeners();
  }

  Future<void> completeOnboarding(int businessId, {String? pin}) async {
    _prefs ??= await SharedPreferences.getInstance();
    this.businessId = businessId;
    await _prefs!.setInt(_kBusinessId, businessId);
    await _prefs!.setBool(_kOnboarded, true);
    if (pin != null && pin.isNotEmpty) {
      await SecureStore.instance.write(_kPinHash, _djb2(pin));
    }
    notifyListeners();
  }

  Future<void> updatePin(String? pin) async {
    _prefs ??= await SharedPreferences.getInstance();
    _locked = false; // changing the PIN must not lock the live session
    if (pin == null || pin.isEmpty) {
      await SecureStore.instance.delete(_kPinHash);
    } else {
      await SecureStore.instance.write(_kPinHash, _djb2(pin));
    }
    notifyListeners();
  }

  bool verifyPin(String input) {
    final stored = SecureStore.instance.read(_kPinHash) ?? '';
    if (stored.isEmpty) return true;
    if (input.length < 4) return false;
    return _djb2(input).toString() == stored;
  }

  static String _djb2(String input) {
    var hash = 5381;
    for (final unit in input.codeUnits) {
      hash = ((hash << 5) + hash) + unit;
    }
    return hash.toUnsigned(31).toString();
  }

  Future<void> setPin(String pin) async {
    _prefs ??= await SharedPreferences.getInstance();
    _locked = false; // the user is right here; only a cold start should lock
    await SecureStore.instance.write(_kPinHash, _djb2(pin));
    notifyListeners();
  }

  void unlock() {
    _locked = false;
    notifyListeners();
  }

  Future<void> lock() async {
    _locked = hasPin;
    notifyListeners();
  }

  bool _handlingAuthExpired = false;

  Future<void> logout() async {
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.remove(_kMobile);
    await SecureStore.instance.delete(_kToken);
    await _prefs!.remove(_kBusinessId);
    await _prefs!.remove(_kOnboarded);
    await _prefs!.remove(_kCurrentUser);
    await SecureStore.instance.delete(_kCurrentRole);
    await _prefs!.remove(_kStaffId);
    await _clearRole();
    await SubscriptionService.instance.reset();
    mobile = null;
    token = null;
    businessId = null;
    currentUser = 'Owner';
    currentRole = 'Owner';
    staffMemberId = null;
    _locked = false;
    notifyListeners();
  }

  Future<void> switchStaffSession({
    required int businessId,
    required String name,
    required UserRole role,
    required String phone,
    int? staffId,
    String? roleTitle,
    Set<StaffPermission>? permissions,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();
    this.businessId = businessId;
    currentUser = name;
    mobile = phone;
    staffMemberId = staffId;
    await _storeRole(role, roleTitle, permissions);
    await _prefs!.setInt(_kBusinessId, businessId);
    await _prefs!.setString(_kCurrentUser, name);
    await _prefs!.setString(_kMobile, phone);
    if (staffId != null) {
      await _prefs!.setInt(_kStaffId, staffId);
    } else {
      await _prefs!.remove(_kStaffId);
    }
    notifyListeners();
  }

  Future<void> switchOwnerSession({String? name}) async {
    _prefs ??= await SharedPreferences.getInstance();
    currentUser = name ?? 'Owner';
    currentRole = 'Owner';
    staffMemberId = null;
    await _clearRole();
    await _prefs!.setString(_kCurrentUser, currentUser);
    await SecureStore.instance.write(_kCurrentRole, 'Owner');
    await _prefs!.remove(_kStaffId);
    notifyListeners();
  }

  Future<void> switchBusiness(int newBusinessId) async {
    _prefs ??= await SharedPreferences.getInstance();
    businessId = newBusinessId;
    await _prefs!.setInt(_kBusinessId, newBusinessId);
    await SubscriptionService.instance.init(businessId: newBusinessId);
    notifyListeners();
  }

  Future<void> switchUser(String name) async {
    _prefs ??= await SharedPreferences.getInstance();
    currentUser = name;
    await _prefs!.setString(_kCurrentUser, name);
    notifyListeners();
  }

  void switchRole(String role) {
    currentRole = role;
    roleCode = null;
    roleTitle = null;
    _staffPermissions = null;
    notifyListeners();
  }

  Future<void> setLocale(String code) async {
    _prefs ??= await SharedPreferences.getInstance();
    localeCode = code;
    await _prefs!.setString(_kLocaleCode, code);
    notifyListeners();
  }

  Future<void> setFlagSecure(bool enabled) async {
    _prefs ??= await SharedPreferences.getInstance();
    flagSecureEnabled = enabled;
    await _prefs!.setBool(_kFlagSecure, enabled);
    await SecurityService.instance.setFlagSecure(enabled);
    notifyListeners();
  }

  Future<void> setBiometricEnabled(bool enabled) async {
    _prefs ??= await SharedPreferences.getInstance();
    biometricEnabled = enabled;
    await _prefs!.setBool(_kBiometric, enabled);
    notifyListeners();
  }

  Future<void> saveGstnApiKey(String key) async {
    _prefs ??= await SharedPreferences.getInstance();
    gstnApiKey = key.trim();
    await SecureStore.instance.write(_kGstnApiKey, gstnApiKey);
    notifyListeners();
  }

  Future<void> deleteBusinessData(int targetBusinessId) async {
    final db = await AppDatabase.instance.database;
    await db.transaction((txn) async {
      Future<void> safeDelete(String table, String where, List<Object?> args) async {
        try {
          await txn.delete(table, where: where, whereArgs: args);
        } catch (e) { ErrorReporter.report(e, where: 'Delete business data'); }
      }

      await safeDelete('invoice_items', 'invoice_id IN (SELECT id FROM invoices WHERE business_id = ?)', [targetBusinessId]);
      await safeDelete('invoices', 'business_id = ?', [targetBusinessId]);
      await safeDelete('quotation_items', 'quotation_id IN (SELECT id FROM quotations WHERE business_id = ?)', [targetBusinessId]);
      await safeDelete('quotations', 'business_id = ?', [targetBusinessId]);
      await safeDelete('return_items', 'return_id IN (SELECT id FROM returns WHERE business_id = ?)', [targetBusinessId]);
      await safeDelete('returns', 'business_id = ?', [targetBusinessId]);
      await safeDelete('sales_order_items', 'order_id IN (SELECT id FROM sales_orders WHERE business_id = ?)', [targetBusinessId]);
      await safeDelete('sales_orders', 'business_id = ?', [targetBusinessId]);
      await safeDelete('purchase_order_items', 'order_id IN (SELECT id FROM purchase_orders WHERE business_id = ?)', [targetBusinessId]);
      await safeDelete('purchase_orders', 'business_id = ?', [targetBusinessId]);
      await safeDelete('delivery_challan_items', 'challan_id IN (SELECT id FROM delivery_challans WHERE business_id = ?)', [targetBusinessId]);
      await safeDelete('delivery_challans', 'business_id = ?', [targetBusinessId]);
      await safeDelete('stock_moves', 'business_id = ?', [targetBusinessId]);
      await safeDelete('customers', 'business_id = ?', [targetBusinessId]);
      await safeDelete('suppliers', 'business_id = ?', [targetBusinessId]);
      await safeDelete('products', 'business_id = ?', [targetBusinessId]);
      await safeDelete('payments', 'business_id = ?', [targetBusinessId]);
      await safeDelete('expenses', 'business_id = ?', [targetBusinessId]);
      await safeDelete('bank_accounts', 'business_id = ?', [targetBusinessId]);
      await safeDelete('cheques', 'business_id = ?', [targetBusinessId]);
      await safeDelete('ledger', 'business_id = ?', [targetBusinessId]);
      await safeDelete('sync_queue', 'business_id = ?', [targetBusinessId]);
      await safeDelete('audit_log', 'business_id = ?', [targetBusinessId]);
      await safeDelete('staff_members', 'business_id = ?', [targetBusinessId]);
      await safeDelete('invoice_customization_settings', 'business_id = ?', [targetBusinessId]);
      await safeDelete('businesses', 'id = ?', [targetBusinessId]);
    });
    await logout();
  }

  /// Permanently deletes the owner account: first on the server (all businesses
  /// and their records), then every local copy on this phone, then signs out.
  /// If the server refuses or fails, NOTHING is wiped here and the error is
  /// rethrown ([AccountDeletionException]), so the person never believes their
  /// data is gone when it is not. Returns how many businesses were deleted.
  Future<int> deleteEntireAccount({String? otp, String? sessionId, String? googleIdToken, String? password}) async {
    if (isStaff) {
      throw AccountDeletionException(
        code: 'STAFF_NOT_ALLOWED',
        message: 'Staff sign-ins belong to your business. Ask the business owner to remove you.',
      );
    }
    final effectiveToken = token ?? SecureStore.instance.read(_kToken);
    if (effectiveToken == null || effectiveToken.isEmpty || effectiveToken == 'null') {
      throw AccountDeletionException(code: 'UNAUTHORIZED', message: 'Sign in again, then delete your account.');
    }
    // 1. Delete on the server. Any failure stops here, before local data is touched.
    final c = ApiClient.instance;
    c.setToken(effectiveToken);
    final deleted = await c.deleteAccount(otp: otp, sessionId: sessionId, googleIdToken: googleIdToken, password: password);

    // 2. Wipe all local SQLite tables
    final db = await AppDatabase.instance.database;
    await db.transaction((txn) async {
      final tables = [
        'invoice_items',
        'invoices',
        'quotation_items',
        'quotations',
        'return_items',
        'returns',
        'sales_order_items',
        'sales_orders',
        'purchase_order_items',
        'purchase_orders',
        'delivery_challan_items',
        'delivery_challans',
        'stock_moves',
        'customers',
        'suppliers',
        'products',
        'payments',
        'expenses',
        'bank_accounts',
        'cheques',
        'ledger',
        'sync_queue',
        'audit_log',
        'staff_members',
        'invoice_customization_settings',
        'businesses',
      ];
      for (final table in tables) {
        try {
          await txn.delete(table);
        } catch (e) { ErrorReporter.report(e, where: 'Delete account data'); }
      }
    });

    // 3. Clear all session preferences, PIN, and subscription
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.clear();
    await SecureStore.instance.deleteAll();
    await SubscriptionService.instance.reset();

    mobile = null;
    token = null;
    businessId = null;
    currentUser = 'Owner';
    currentRole = 'Owner';
    staffMemberId = null;
    roleCode = null;
    roleTitle = null;
    _staffPermissions = null;
    cloudUserId = null;
    cloudEmail = null;
    cloudName = null;
    cloudAvatarUrl = null;
    cloudProvider = null;
    cloudBusinessId = null;
    _locked = false;

    notifyListeners();
    return deleted;
  }

  void refresh() => notifyListeners();
}
