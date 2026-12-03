import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api_client.dart';
import '../core/models.dart';
import '../core/session.dart';
import '../core/subscription_service.dart';
import '../core/sync_service.dart';
import '../data/repositories.dart';

/// Bidirectional cloud sync manager with health ping, exponential backoff,
/// offline queue dispatch, and local SQLite delta reconciliation.
class SyncEngine extends ChangeNotifier {
  SyncEngine._();
  static final SyncEngine instance = SyncEngine._();

  static const String _kLastSyncTimeKey = 'sync.last_server_time';

  final ApiClient apiClient = ApiClient();
  late final SyncService _service = SyncService(apiClient);
  SyncService get service => _service;

  bool syncing = false;
  bool isOnline = false;
  DateTime? lastSyncedAt;
  int pendingCount = 0;
  String? lastError;
  String? lastSyncResultSummary;
  int lastPushedCount = 0;
  int lastPulledCount = 0;
  Timer? _autoSyncTimer;

  /// Increments whenever changes from other devices were applied, so open
  /// screens can reload instead of showing stale data.
  final ValueNotifier<int> remoteDataVersion = ValueNotifier<int>(0);

  bool get isAuthError =>
      lastError != null &&
      (lastError!.toLowerCase().contains('expired') ||
          lastError!.toLowerCase().contains('invalid token') ||
          lastError!.toLowerCase().contains('sign in') ||
          lastError!.toLowerCase().contains('reconnect'));

  Future<bool> checkConnectivity() async {
    final online = await _service.checkHealth();
    if (isOnline != online) {
      isOnline = online;
      notifyListeners();
    }
    return online;
  }

  Future<void> refreshPending() async {
    try {
      final newCount = await Repository.instance.pendingSyncCount();
      if (pendingCount != newCount) {
        pendingCount = newCount;
        notifyListeners();
      }
    } catch (_) {}
  }

  Timer? _debounceTimer;

  void startAutoSync({Duration interval = const Duration(seconds: 45)}) {
    _autoSyncTimer?.cancel();
    if (!SubscriptionService.instance.canAccessMultiDeviceSync) {
      return;
    }
    _autoSyncTimer = Timer.periodic(interval, (_) {
      if (SubscriptionService.instance.canAccessMultiDeviceSync) {
        syncNow();
      } else {
        stopAutoSync();
      }
    });
  }

  void stopAutoSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  /// Trigger a debounced background sync when an entity is saved locally.
  void triggerSync({Duration debounce = const Duration(seconds: 2)}) {
    _debounceTimer?.cancel();
    if (!SubscriptionService.instance.canAccessMultiDeviceSync) {
      return;
    }
    _debounceTimer = Timer(debounce, () {
      final session = Repository.instance.session;
      if (!syncing && session.token != null && session.token!.isNotEmpty) {
        if (SubscriptionService.instance.canAccessMultiDeviceSync) {
          syncNow();
        }
      }
    });
  }

  Future<void> syncNow({bool force = false}) async {
    if (syncing) return;
    if (!SubscriptionService.instance.canAccessMultiDeviceSync) {
      lastError = 'Multi-device cloud sync requires Silver plan or above';
      notifyListeners();
      return;
    }
    syncing = true;
    lastError = null;
    notifyListeners();

    var pushedCount = 0;
    var pulledCount = 0;

    try {
      if (force) {
        await Repository.instance.resetFailedSyncRecords();
      }

      // 1. Verify Reachability
      final online = await checkConnectivity();
      if (!online) {
        lastError =
            'Cloud server unreachable at ${apiClient.baseUrl}. Start the AWS instance or update the Backend Server URL.';
        return;
      }

      // Configure session credentials onto ApiClient
      final session = Repository.instance.session;
      final currentToken = session.token?.trim();
      if (currentToken == null || currentToken.isEmpty || currentToken == 'null' || currentToken == 'undefined') {
        lastError = 'Sign in to Billket Cloud before syncing.';
        return;
      }

      // If token is expired or close to expiry, proactively attempt token refresh
      if (Session.isTokenExpired(currentToken)) {
        apiClient.setToken(currentToken);
        final refreshedToken = await apiClient.refreshToken();
        if (refreshedToken != null) {
          await session.updateToken(refreshedToken);
        } else {
          lastError = 'Cloud session expired. Tap to reconnect account.';
          return;
        }
      } else {
        apiClient.setToken(currentToken);
      }

      var cloudBizId = session.cloudBusinessId;
      if ((cloudBizId == null || cloudBizId.isEmpty) && session.token != null) {
        try {
          final res = await apiClient.get('/api/v1/businesses');
          if (res.statusCode == 200) {
            final decoded = jsonDecode(res.body);
            if (decoded is List && decoded.isNotEmpty && decoded.first['id'] != null) {
              final fetchedId = decoded.first['id'].toString();
              await session.setCloudBusinessId(fetchedId);
              cloudBizId = fetchedId;
            }
          }
        } catch (_) {}
      }

      if (cloudBizId != null && cloudBizId.isNotEmpty) {
        apiClient.setBusinessId(cloudBizId);
      } else if (session.businessId != null) {
        apiClient.setBusinessId(session.businessId.toString());
      }

      final activeBizId = session.businessId;

      // 2. Push Phase: only this business's changes go to this cloud business.
      final queue = await Repository.instance.syncQueue(businessId: activeBizId);
      final readyRecords = <SyncRecord>[];
      for (final record in queue) {
        // Exponential backoff check for failed items
        if (!force && record.attempts > 0) {
          final backoffSecs = min(300, pow(2, record.attempts).toInt());
          final createdTime = DateTime.tryParse(record.createdAt);
          if (createdTime != null &&
              DateTime.now().difference(createdTime).inSeconds < backoffSecs) {
            continue;
          }
        }
        readyRecords.add(record);
      }

      for (var i = 0; i < readyRecords.length; i += 50) {
        final end = min(i + 50, readyRecords.length);
        final chunk = readyRecords.sublist(i, end);

        // Enrich payload if missing or plain text
        final enrichedChunk = <SyncRecord>[];
        for (final rec in chunk) {
          if (rec.payload == null ||
              rec.payload!.isEmpty ||
              (!rec.payload!.startsWith('{') && !rec.payload!.startsWith('['))) {
            final resolved = await Repository.instance.resolveSyncPayload(rec.entity, rec.entityId);
            if (resolved != null) {
              enrichedChunk.add(rec.copyWith(payload: resolved));
            } else {
              enrichedChunk.add(rec);
            }
          } else {
            enrichedChunk.add(rec);
          }
        }

        try {
          await _service.pushBatch(enrichedChunk, cloudBusinessId: cloudBizId);
          for (final rec in enrichedChunk) {
            await Repository.instance.markSyncSuccess(rec.id!);
            pushedCount++;
          }
        } catch (batchError) {
          // Fallback to sequential to isolate the failing record
          var authFailed = false;
          for (final rec in enrichedChunk) {
            try {
              await _service.push(rec, cloudBusinessId: cloudBizId);
              await Repository.instance.markSyncSuccess(rec.id!);
              pushedCount++;
            } catch (singleError) {
              final errStr = singleError.toString();
              if (errStr.contains('Invalid token') || errStr.contains('Token expired') || errStr.contains('401')) {
                lastError = 'Cloud session expired. Tap to reconnect account.';
                await Repository.instance.markSyncFailed(rec.id!, errStr);
                authFailed = true;
                break;
              } else {
                lastError = errStr;
                await Repository.instance.markSyncFailed(rec.id!, errStr);
              }
            }
          }
          if (authFailed) break;
        }
      }

      // 3. Pull Phase: Fetch cloud changes created or updated since last sync
      final pullBizId = (cloudBizId != null && cloudBizId.isNotEmpty) ? cloudBizId : session.businessId?.toString();
      if (pullBizId != null) {
        final prefs = await SharedPreferences.getInstance();
        final businessCursorKey = '$_kLastSyncTimeKey.$pullBizId';
        var currentSince = prefs.getString(businessCursorKey);

        // Migrate the previous global cursor once, binding it to the business
        // that was active when this app version first performs a sync.
        const legacyCursorBusinessKey = 'sync.last_server_time.business_id';
        if (currentSince == null && prefs.getString(legacyCursorBusinessKey) == null) {
          final legacyCursor = prefs.getString(_kLastSyncTimeKey);
          if (legacyCursor != null && legacyCursor.isNotEmpty) {
            currentSince = legacyCursor;
            await prefs.setString(businessCursorKey, legacyCursor);
            await prefs.setString(legacyCursorBusinessKey, pullBizId);
          }
        }

        // Changes that could not be applied on an earlier run are retried first.
        pulledCount += await Repository.instance.retryParkedRemoteChanges();

        const pageSize = 100;
        for (var page = 0; page < 1000; page++) {
          final pullResult = await _service.pull(pullBizId, since: currentSince, limit: pageSize);
          final changes = pullResult['changes'] as List<Map<String, dynamic>>;

          for (final change in changes) {
            try {
              await Repository.instance.reconcileRemoteChange(change);
              pulledCount++;
            } catch (e) {
              // One bad change must neither block every later change (the cursor
              // could never move past it) nor be lost: keep it and retry later.
              await Repository.instance.parkRemoteChange(change, e.toString());
            }
          }

          final serverTime = pullResult['serverTime'] as String?;
          final cursorMoved = serverTime != null && serverTime != currentSince;
          if (serverTime != null) {
            await prefs.setString(businessCursorKey, serverTime);
            currentSince = serverTime;
          }

          final hasMore = (pullResult['hasMore'] as bool?) ?? changes.length >= pageSize;
          if (!hasMore || !cursorMoved) break;
        }
      }

      lastPushedCount = pushedCount;
      lastPulledCount = pulledCount;
      if (pulledCount > 0) remoteDataVersion.value++;
      if (pushedCount == 0 && pulledCount == 0) {
        lastSyncResultSummary = 'Up to date';
      } else if (pushedCount > 0 && pulledCount > 0) {
        lastSyncResultSummary = '$pushedCount pushed, $pulledCount pulled';
      } else if (pushedCount > 0) {
        lastSyncResultSummary = '$pushedCount pushed';
      } else {
        lastSyncResultSummary = '$pulledCount pulled';
      }

      lastSyncedAt = DateTime.now();
      lastError = null;

      // Once per business, after this phone has the latest changes: send the
      // owner's staff list so every staff member can sign in on their own phone.
      final staffBiz = Repository.instance.session.businessId;
      if (staffBiz != null && !Repository.instance.session.isStaff) {
        try {
          await Repository.instance.shareStaffWithCloudOnce(staffBiz);
        } catch (_) {}
      }
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('Invalid token') || errStr.contains('Token expired') || errStr.contains('401')) {
        lastError = 'Cloud session expired. Tap to reconnect account.';
      } else {
        lastError = errStr;
      }
    } finally {
      syncing = false;
      await refreshPending();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    stopAutoSync();
    super.dispose();
  }
}
