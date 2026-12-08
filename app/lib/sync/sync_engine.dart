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
import 'cloud_business_match.dart';
import '../core/error_reporter.dart';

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
    } catch (e) { ErrorReporter.report(e, where: 'Sync: counting waiting records'); }
  }

  /// Businesses already checked for records that missed their sync entry.
  final Set<int> _seriesAsked = {};
  final Set<int?> _restoredThisRun = {};

  /// The cloud business [localId] syncs to, linking it safely if needed.
  Future<String?> cloudBusinessFor(int localId) => _cloudBusinessFor(localId, Repository.instance.session);

  Future<String?> _cloudBusinessFor(int localId, Session session) async {
    final repo = Repository.instance;
    final linked = await repo.cloudBusinessIdFor(localId);
    if (linked != null) return linked;
    try {
      final res = await apiClient.get('/api/v1/businesses');
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(res.body);
      if (decoded is! List) return null;
      final cloud = decoded.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
      final local = await repo.getBusiness(localId);
      if (local == null) return null;
      final links = await repo.linkedCloudBusinesses();
      final pick = pickCloudBusiness(
        localName: local.name,
        localGstin: local.gstin,
        localPhone: local.phone,
        cloud: cloud,
        linkedToOtherLocal: {for (final e in links.entries) if (e.value != localId) e.key},
        localBusinessCount: (await repo.allBusinesses()).length,
        previousLink: session.cloudBusinessId,
      );
      if (pick == null) return null;
      if (!await repo.linkCloudBusiness(localId, pick)) return null;
      await session.setCloudBusinessId(pick);
      return pick;
    } catch (e, st) {
      ErrorReporter.report(e, stack: st, where: 'Sync: linking business');
      return null;
    }
  }
  final Set<int> _repairedBusinesses = <int>{};

  // Automatic syncs run in the background, so a failure must be told to the
  // shopkeeper, not only kept in [lastError]. Shown once when it starts (or
  // changes), not on every retry; "all good again" clears it.
  String? _announcedError;
  void _announceProblem() {
    final err = lastError;
    if (err == null) {
      _announcedError = null;
      return;
    }
    if (err == _announcedError) return;
    _announcedError = err;
    // No internet / server briefly away: nothing is lost (bills stay on the
    // phone and upload later), so no popup; the sync icon shows it. Any other
    // problem pops up at most once every 6 hours, and is always listed under
    // Problems.
    final offline = _looksOffline(err);
    final now = DateTime.now();
    final quiet = _lastSyncPopup != null && now.difference(_lastSyncPopup!) < const Duration(hours: 6);
    final show = !offline && !quiet;
    if (show) _lastSyncPopup = now;
    ErrorReporter.report(err, where: 'Sync', message: 'Sync problem: $err', show: show);
  }

  DateTime? _lastSyncPopup;

  static bool _looksOffline(String err) {
    final e = err.toLowerCase();
    return e.contains('cannot reach') || e.contains('socketexception') || e.contains('failed host lookup') ||
        e.contains('timeout') || e.contains('timed out') || e.contains('connection') || e.contains('network') ||
        e.contains('502') || e.contains('503') || e.contains('504') ||
        // Not signed in to the cloud (e.g. a Free plan kept on this phone): a
        // state, not a failure; shown on the sync icon, never as a popup.
        e.contains('sign in to billket cloud');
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
    // The server asked this phone to slow down (HTTP 429): skip this turn
    // instead of retrying straight away. Nothing is lost; it syncs later.
    if (ApiClient.instance.rateLimitedFor != null) return;
    // Plans without sync (Free, Starter, or a plan that has ended) never upload,
    // but a business's own data already in the cloud is always downloaded back:
    // someone who signs in again after months gets the same data and bills.
    final pullOnly = !SubscriptionService.instance.canAccessMultiDeviceSync;
    if (pullOnly && !force && _restoredThisRun.contains(Repository.instance.session.businessId)) {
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
        // Usually no internet, or the server is restarting for a minute.
        // Nothing is lost: changes stay on this phone and sync by themselves.
        lastError =
            'Cannot reach the Billket server right now. Your work is saved on this phone and will sync automatically when the connection is back.';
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

      final activeBizId = session.businessId;
      if (activeBizId == null) return;
      // Each local business syncs only to its own cloud business. When the link
      // is not known yet it is worked out once, safely; if it cannot be told
      // for sure, nothing is sent (the bills stay on this phone) rather than
      // risking them landing in another business.
      final cloudBizId = await _cloudBusinessFor(activeBizId, session);
      if (cloudBizId == null) {
        lastError = 'This business is not linked to a cloud business yet, so it is not syncing. '
            'Your bills are safe on this phone. Check the business name/GSTIN matches the one in your account.';
        return;
      }
      apiClient.setBusinessId(cloudBizId);

      if (!pullOnly) {
      // This phone's own bill series, asked once (it never changes). Bills made
      // before the answer arrives use the plain series, as before.
      if (!_seriesAsked.contains(activeBizId)) {
        try {
          if (await Repository.instance.invoiceSeriesCode(activeBizId) == null) {
            final code = await _service.invoiceSeries(cloudBizId, await Repository.instance.syncDeviceId());
            if (code != null) {
              await Repository.instance.setInvoiceSeriesCode(activeBizId, code);
              _seriesAsked.add(activeBizId);
            }
          } else {
            _seriesAsked.add(activeBizId);
          }
        } catch (e) { ErrorReporter.report(e, where: 'Sync: bill series'); }
      }

      // Once per app run: queue any record that missed its sync entry (e.g. the
      // app crashed right after saving it on an older version).
      if (_repairedBusinesses.add(activeBizId)) {
        try {
          await Repository.instance.repairUnsentRecords(activeBizId);
        } catch (e) { ErrorReporter.report(e, where: 'Sync: repair unsent records'); }
      }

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

      }

      // 3. Pull Phase: Fetch cloud changes created or updated since last sync
      final String? pullBizId = cloudBizId;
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
              ErrorReporter.report(e, where: 'Sync: apply downloaded change');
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
      if (pullOnly) {
        _restoredThisRun.add(activeBizId);
        lastSyncResultSummary = pulledCount > 0
            ? '$pulledCount restored from cloud'
            : 'Saved on this phone (sync between phones is on Silver and above)';
      }

      // Once per business, after this phone has the latest changes: send the
      // owner's staff list so every staff member can sign in on their own phone.
      final staffBiz = Repository.instance.session.businessId;
      if (!pullOnly && staffBiz != null && !Repository.instance.session.isStaff) {
        try {
          await Repository.instance.shareStaffWithCloudOnce(staffBiz);
        } catch (e) { ErrorReporter.report(e, where: 'Sync: share staff'); }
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
      _announceProblem();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    stopAutoSync();
    super.dispose();
  }
}
