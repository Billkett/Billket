import 'dart:convert';

import '../data/repositories.dart';
import '../sync/sync_engine.dart';
import 'business_service.dart';
import 'models.dart';
import 'session.dart';
import 'staff_permissions.dart';

/// Why a staff sign-in through the cloud did not work.
class StaffCloudLoginException implements Exception {
  StaffCloudLoginException(this.message, {this.wrongPin = false, this.lockedMinutes, this.offline = false});

  final String message;

  /// The PIN (or number) was wrong: counts toward the 3-tries lock.
  final bool wrongPin;

  /// The server locked this number for this many minutes.
  final int? lockedMinutes;

  /// No internet / server not reachable.
  final bool offline;

  @override
  String toString() => message;
}

/// Staff sign-in on the staff member's own phone: the server checks the
/// mobile + PIN the owner set, then this phone links to the owner's business
/// and downloads its data. Works on a fresh install.
class StaffCloudLogin {
  StaffCloudLogin._();

  static Future<StaffMember> signIn({required String phone, required String pin}) async {
    final client = SyncEngine.instance.apiClient;
    final Map<String, dynamic> body;
    try {
      final res = await client.post('/api/v1/auth/staff/login', {'phone': phone, 'pin': pin},
          timeout: const Duration(seconds: 20));
      final decoded = res.body.isEmpty ? <String, dynamic>{} : jsonDecode(res.body);
      final map = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
      if (res.statusCode == 429) {
        final text = (map['error'] ?? '').toString();
        final mins = int.tryParse(RegExp(r'(\d+)\s*min').firstMatch(text)?.group(1) ?? '');
        final secs = (map['retryAfter'] ?? map['remainingSeconds']) as num?;
        throw StaffCloudLoginException(
          text.isNotEmpty ? text : 'Too many wrong attempts. Try again later.',
          lockedMinutes: mins ?? (secs != null ? (secs / 60).ceil() : 30),
        );
      }
      if (res.statusCode == 401) {
        throw StaffCloudLoginException(
          (map['error'] ?? 'Wrong PIN, or this number is not added as staff.').toString(),
          wrongPin: true,
        );
      }
      if (res.statusCode >= 400) {
        throw StaffCloudLoginException((map['error'] ?? 'Staff sign-in failed (${res.statusCode}).').toString());
      }
      body = map;
    } on StaffCloudLoginException {
      rethrow;
    } catch (_) {
      throw StaffCloudLoginException(
        'No internet connection. Signing in as staff on a new phone needs internet once.',
        offline: true,
      );
    }
    return applyLoginResponse(body, pin: pin);
  }

  /// Links this phone to the business in [body] (the server's reply) and
  /// starts the staff session. Separate from the network call so it can be
  /// tested.
  static Future<StaffMember> applyLoginResponse(Map<String, dynamic> body,
      {required String pin, bool syncAfter = true}) async {
    final token = (body['token'] ?? '').toString();
    final staffJson = Map<String, dynamic>.from(body['staff'] as Map? ?? const {});
    final bizJson = Map<String, dynamic>.from(body['business'] as Map? ?? const {});
    if (token.isEmpty || staffJson.isEmpty || bizJson.isEmpty) {
      throw StaffCloudLoginException('Unexpected reply from the server. Please try again.');
    }
    final repo = Repository.instance;
    final session = repo.session;
    final dto = BusinessDto.fromJson(bizJson);

    // 1. The business on this phone (re-used when it is already here).
    final localBizId = await _linkBusiness(dto);

    // 2. Cloud session for this staff member.
    SyncEngine.instance.apiClient.setToken(token);
    await session.updateToken(token);
    await session.setCloudBusinessId(dto.id);
    await session.completeOnboarding(localBizId);
    await session.switchBusiness(localBizId);

    // 3. The staff member, with the access the owner gave them.
    final role = UserRole.fromCode(staffJson['role']?.toString());
    final permsRaw = staffJson['permissions'];
    final perms = permsRaw is List ? parsePermissionKeys(permsRaw) : null;
    final staff = StaffMember(
      businessId: localBizId,
      name: (staffJson['name'] ?? 'Staff').toString(),
      phone: (staffJson['phone'] ?? '').toString(),
      role: role,
      pin: pin,
      roleTitle: staffJson['roleTitle']?.toString(),
      permissions: perms == null ? null : permissionKeys(perms),
    );
    final staffId = await repo.cacheSignedInStaff(staff, uid: staffJson['syncUid']?.toString());
    await session.switchStaffSession(
      businessId: localBizId,
      name: staff.name,
      role: role,
      phone: staff.phone,
      staffId: staffId,
      roleTitle: staff.roleTitle,
      permissions: perms,
    );

    // 4. Download the business's bills, items and parties.
    if (syncAfter) {
      try {
        await SyncEngine.instance.syncNow(force: true);
      } catch (_) {
        // The regular background sync retries.
      }
    }
    return staff.copyWith(id: staffId);
  }

  static Future<int> _linkBusiness(BusinessDto dto) async {
    final repo = Repository.instance;
    final exp = dto.subscriptionExpiresAt != null ? DateTime.tryParse(dto.subscriptionExpiresAt!) : null;
    final paid = exp != null && exp.isAfter(DateTime.now());
    final tier = paid ? dto.subscriptionTier : (dto.phone == '9999999999' ? dto.subscriptionTier : 'free');
    final existing = await repo.allBusinesses();
    Business? match;
    for (final b in existing) {
      final sameGstin = (dto.gstin?.isNotEmpty ?? false) && b.gstin == dto.gstin;
      final samePhone = (dto.phone?.isNotEmpty ?? false) && b.phone == dto.phone;
      final sameName = b.name.trim().toLowerCase() == dto.name.trim().toLowerCase();
      if (sameGstin || samePhone || sameName) {
        match = b;
        break;
      }
    }
    final linked = Business(
      name: dto.name,
      ownerName: dto.ownerName,
      phone: dto.phone,
      email: dto.email,
      gstin: dto.gstin,
      pan: dto.pan,
      address: dto.address,
      city: dto.city,
      state: dto.state,
      pinCode: dto.pinCode,
      country: dto.country,
      industry: dto.industry,
      taxRegistered: dto.taxRegistered,
      invoicePrefix: dto.invoicePrefix,
      currency: dto.currency,
      subscriptionTier: tier,
      subscriptionStatus: dto.subscriptionStatus,
      subscriptionExpiresAt: paid ? dto.subscriptionExpiresAt : null,
      upiId: dto.upiId,
    );
    if (match?.id != null) {
      // Keep this phone's own numbering and settings; refresh the profile.
      final updated = match!.copyWith(
        name: dto.name.isNotEmpty ? dto.name : match.name,
        ownerName: dto.ownerName ?? match.ownerName,
        phone: dto.phone ?? match.phone,
        gstin: dto.gstin ?? match.gstin,
        address: dto.address ?? match.address,
        city: dto.city ?? match.city,
        state: dto.state ?? match.state,
        taxRegistered: dto.taxRegistered,
        subscriptionTier: tier,
        subscriptionStatus: dto.subscriptionStatus,
        subscriptionExpiresAt: paid ? dto.subscriptionExpiresAt : null,
        upiId: dto.upiId ?? match.upiId,
      );
      await repo.updateBusinessFromCloud(updated, match.id!);
      return match.id!;
    }
    return repo.createBusiness(linked);
  }
}
