import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api_client.dart';
import '../core/client_platform.dart';
import '../core/models.dart';
import '../core/session.dart';
import '../core/subscription_service.dart';
import '../core/sync_service.dart';
import '../data/repositories.dart';
import 'cloud_business_match.dart';
import 'live_updates.dart';
import '../core/error_reporter.dart';

/// Bidirectional cloud sync manager with health ping, exponential backoff,
/// offline queue dispatch, and local SQLite delta reconciliation.
class SyncEngine extends ChangeNotifier {
  SyncEngine._();
  static final SyncEngine instance = SyncEngine._();

  static const String _kLastSyncTimeKey = 'sync.last_server_time';

  final ApiClient apiClient = ApiClient();
  late final SyncService _service = SyncService(apiClient);

  /// Live connection to the server: changes made on another phone or on the web
  /// arrive within a second. Off in tests and while the app is in the background.
  @visibleForTesting
  static bool liveEnabled = !kIsWeb && !Platform.environment.containsKey('FLUTTER_TEST');
  late final LiveUpdates _live = LiveUpdates(onChanges: triggerSync, clientId: ApiClient.liveClientId);
  bool _inBackground = false;

  /// How long a form waits for the server to confirm a save (none in tests,
  /// where there is no server).
  @visibleForTesting
  static Duration cloudConfirmTimeout =
      Platform.environment.containsKey('FLUTTER_TEST') ? Duration.zero : const Duration(seconds: 10);

  /// True while the live connection is open.
  bool get liveConnected => _live.connected;

  /// Waits until a record just saved has reached the cloud (online-only: a bill is
  /// "saved" once the server has it). Saving already started its upload; this only
  /// watches it. Returns slow when the connection is too slow to tell in time: the
  /// upload carries on by itself.
  Future<CloudSaveResult> confirmCloudSave({
    required int businessId,
    required String entity,
    required int entityId,
    Duration? timeout,
    @visibleForTesting Duration poll = const Duration(milliseconds: 150),
  }) async {
    final end = DateTime.now().add(timeout ?? cloudConfirmTimeout);
    triggerSync();
    ({String status, String? error})? last;
    while (true) {
      last = await Repository.instance.pendingSyncFor(businessId, entity, entityId);
      if (last == null) return const CloudSaveResult(CloudSaveOutcome.saved);
      if (last.status == 'failed' && isPlanLimitError(last.error)) {
        return CloudSaveResult(CloudSaveOutcome.refused, _cleanError(last.error));
      }
      if (!DateTime.now().isBefore(end)) break;
      await Future<void>.delayed(poll);
    }
    if (last.status == 'failed' && (last.error ?? '').isNotEmpty) {
      return CloudSaveResult(CloudSaveOutcome.refused, _cleanError(last.error));
    }
    return const CloudSaveResult(CloudSaveOutcome.slow);
  }

  static String? _cleanError(String? e) => e?.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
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

  String? _reportBusinessId;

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
      await _refreshQueueHealth();
      final newCount = await Repository.instance.pendingSyncCount();
      if (pendingCount != newCount) {
        pendingCount = newCount;
        notifyListeners();
      }
    } catch (e) { ErrorReporter.report(e, where: 'Sync: counting waiting records'); }
  }

  /// Businesses already checked for records that missed their sync entry.
  final Set<int> _seriesAsked = {};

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
      if (pick == null) {
        // The matching cloud business may be linked to an empty duplicate of
        // this business (left by an interrupted sign-in): take the link back.
        final repaired = await _reclaimFromEmptyCopy(localId, local, cloud, repo);
        if (repaired == null) return null;
        await session.setCloudBusinessId(repaired);
        return repaired;
      }
      if (!await repo.linkCloudBusiness(localId, pick)) return null;
      await session.setCloudBusinessId(pick);
      return pick;
    } catch (e, st) {
      ErrorReporter.report(e, stack: st, where: 'Sync: linking business');
      return null;
    }
  }
  Future<String?> _reclaimFromEmptyCopy(int localId, Business local, List<Map<String, dynamic>> cloud, Repository repo) async {
    String norm(Object? v) => (v ?? '').toString().trim().toLowerCase();
    final gstin = norm(local.gstin);
    final same = cloud.where((c) => gstin.isNotEmpty ? norm(c['gstin']) == gstin : norm(c['name']) == norm(local.name)).toList();
    if (same.length != 1) return null;
    final id = same.single['id']?.toString();
    if (id == null || id.isEmpty) return null;
    return await repo.takeCloudLinkFromEmptyCopy(localId, id) ? id : null;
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

  /// Online-only: every change is uploaded within a second (see
  /// [triggerSync]); this timer only brings in changes made elsewhere. Plans
  /// with several phones / the web check every 45 s; one-phone plans (Free,
  /// Starter) have nothing elsewhere, so a slow check is enough.
  /// The server refused a record because the plan's limit is reached (for
  /// example the Free plan's 10 sales bills a year).
  static bool isPlanLimitError(String? error) {
    if (error == null) return false;
    final e = error.toLowerCase();
    return e.contains('plan limit') || e.contains('subscription_limit_reached');
  }

  /// The plan the last plan-limit refusal happened on. Refused records are not
  /// sent again until the plan changes (or the user taps "Try again"), so the
  /// phone does not keep asking the server for something it will refuse.
  String? _planLimitPlan;
  bool _watchingPlan = false;

  static String _planKey() {
    final plan = SubscriptionService.instance;
    return '${plan.currentTier.name}|${plan.isExpired}';
  }

  void _onPlanChanged() {
    if (_planLimitPlan != null && _planLimitPlan != _planKey()) {
      _planLimitPlan = null;
      triggerSync();
    }
  }

  void startAutoSync({Duration? interval}) {
    if (!_watchingPlan) {
      _watchingPlan = true;
      SubscriptionService.instance.addListener(_onPlanChanged);
    }
    _autoSyncTimer?.cancel();
    final every = interval ??
        (SubscriptionService.instance.canAccessMultiDeviceSync ? const Duration(seconds: 45) : const Duration(minutes: 5));
    _autoSyncTimer = Timer.periodic(every, (_) {
      // With the live connection open, changes arrive by themselves: the timer is
      // only a safety net, so the server isn't asked every 45 seconds by every phone.
      final last = lastSyncedAt;
      if (_live.connected && last != null && DateTime.now().difference(last) < const Duration(minutes: 3)) return;
      syncNow();
    });
  }

  void stopAutoSync() {
    _live.stop();
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  /// Trigger a debounced background sync when an entity is saved locally.
  /// Uploads a saved change straight away (online-only). Several saves in a
  /// row (a bill with its stock and payment) go up together. If a sync is
  /// already running, it tries again right after.
  void triggerSync({Duration debounce = const Duration(milliseconds: 400)}) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () {
      final session = Repository.instance.session;
      if (session.token == null || session.token!.isEmpty) return;
      if (syncing) {
        triggerSync(debounce: const Duration(milliseconds: 800));
      } else {
        syncNow();
      }
    });
  }

  Future<void> syncNow({bool force = false}) async {
    if (syncing) return;
    // The server asked this phone to slow down (HTTP 429): skip this turn
    // instead of retrying straight away. Nothing is lost; it syncs later.
    if (ApiClient.instance.rateLimitedFor != null) return;
    syncing = true;
    lastError = null;
    // Set again below once this run knows the signed-in cloud business.
    _reportBusinessId = null;
    notifyListeners();

    var pushedCount = 0;
    _setPhase(SyncPhase.connecting, reset: true);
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
            'Cannot reach Billket Cloud right now. Waiting changes are saved the moment the connection is back.';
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
            'Check that the business name and GSTIN match the ones in your account.';
        return;
      }
      apiClient.setBusinessId(cloudBizId);
      _reportBusinessId = cloudBizId;

      {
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
      final planNow = _planKey();
      for (final record in queue) {
        if (!force && isPlanLimitError(record.lastError) && _planLimitPlan == planNow) continue;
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

      uploadTotal = readyRecords.length;
      if (readyRecords.isNotEmpty) _setPhase(SyncPhase.uploading);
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
          uploadDone = pushedCount;
          notifyListeners();
        } catch (batchError) {
          // Fallback to sequential to isolate the failing record
          var authFailed = false;
          for (final rec in enrichedChunk) {
            try {
              await _service.push(rec, cloudBusinessId: cloudBizId);
              await Repository.instance.markSyncSuccess(rec.id!);
              pushedCount++;
              uploadDone = pushedCount;
              notifyListeners();
            } catch (singleError) {
              final errStr = singleError.toString();
              if (errStr.contains('Invalid token') || errStr.contains('Token expired') || errStr.contains('401')) {
                lastError = 'Cloud session expired. Tap to reconnect account.';
                await Repository.instance.markSyncFailed(rec.id!, errStr);
                authFailed = true;
                break;
              } else if (isPlanLimitError(errStr)) {
                _planLimitPlan = _planKey();
                lastError = 'Plan limit reached. Upgrade to save the rest to the cloud.';
                await Repository.instance.markSyncFailed(rec.id!, errStr);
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
        _setPhase(SyncPhase.downloading);
        for (var page = 0; page < 1000; page++) {
          final pullResult = await _service.pull(pullBizId, since: currentSince, limit: pageSize);
          final changes = pullResult['changes'] as List<Map<String, dynamic>>;

          for (final change in changes) {
            try {
              await Repository.instance.reconcileRemoteChange(change);
              pulledCount++;
              downloadDone = pulledCount;
              if (pulledCount % 10 == 0) notifyListeners();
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
      await _markSyncOk();
      lastError = null;

      final liveToken = Repository.instance.session.token;
      if (liveEnabled && !_inBackground && pullBizId != null && liveToken != null && liveToken.isNotEmpty) {
        _live.ensure(baseUrl: apiClient.baseUrl, token: liveToken, businessId: pullBizId);
      }

      // Once per business, after this phone has the latest changes: send the
      // owner's staff list so every staff member can sign in on their own phone.
      final staffBiz = Repository.instance.session.businessId;
      if (staffBiz != null && !Repository.instance.session.isStaff) {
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
      _setPhase(lastError == null ? SyncPhase.done : SyncPhase.failed);
      await refreshPending();
      // Keeps this phone listed (with its name and last sync) on the devices list.
      final reportTo = _reportBusinessId;
      if (reportTo != null && isOnline) {
        await _reportStatus(reportTo, appState: 'active');
      }
      _announceProblem();
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Offline use: what this phone tells the server, and what it learns back.
  // ---------------------------------------------------------------------------

  /// A change the server refused this many times is "stuck": it is not just
  /// waiting for the internet, someone has to look at it.
  static const int stuckAfterAttempts = 3;

  /// An open app reports at most this often when nothing changed (server load
  /// with thousands of phones); a change is reported straight away.
  static const Duration reportEvery = Duration(minutes: 4);

  static const String _kLastOkSyncKey = 'sync.last_ok_at';
  static const String _kDeviceNameKey = 'sync.device_name';

  /// Where the current sync is, for the sync screen's animation.
  SyncPhase phase = SyncPhase.idle;
  int uploadTotal = 0;
  int uploadDone = 0;
  int downloadDone = 0;

  void _setPhase(SyncPhase next, {bool reset = false}) {
    if (reset) {
      uploadTotal = 0;
      uploadDone = 0;
      downloadDone = 0;
    }
    phase = next;
    notifyListeners();
  }

  /// True once this phone has downloaded from the cloud at least once (for
  /// the business now open); the first time, the full sync screen is shown.
  Future<bool> hasDownloadedBefore() async {
    try {
      final localBiz = Repository.instance.session.businessId;
      if (localBiz == null) return true;
      final cloud = await Repository.instance.cloudBusinessIdFor(localBiz);
      if (cloud == null) return false;
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getString('$_kLastSyncTimeKey.$cloud') ?? '').isNotEmpty;
    } catch (_) {
      return true;
    }
  }

  /// Health of this phone's upload queue (waiting / stuck), for the banners.
  SyncQueueHealth queueHealth = const SyncQueueHealth();

  /// Last time a sync with the cloud fully succeeded (kept across restarts).
  DateTime? lastOkSyncAt;

  /// Name the user gave this phone (shown to the web and other phones).
  String? customDeviceName;

  String? _lastReportSignature;
  DateTime? _lastReportAt;

  /// Reads what is kept across restarts. An install that never stored a last
  /// sync time starts counting now, so nobody is locked out by an update.
  Future<void> loadOfflineState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = DateTime.tryParse(prefs.getString(_kLastOkSyncKey) ?? '');
      if (stored == null) {
        lastOkSyncAt = DateTime.now();
        await prefs.setString(_kLastOkSyncKey, lastOkSyncAt!.toIso8601String());
      } else {
        lastOkSyncAt = stored;
      }
      final name = prefs.getString(_kDeviceNameKey)?.trim();
      customDeviceName = (name == null || name.isEmpty) ? null : name;
      await _refreshQueueHealth();
      notifyListeners();
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: load offline state');
    }
  }

  Future<void> _markSyncOk() async {
    lastOkSyncAt = DateTime.now();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kLastOkSyncKey, lastOkSyncAt!.toIso8601String());
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: save last sync time');
    }
  }

  /// Renames this phone for the web and other phones ('' = automatic name).
  Future<void> setDeviceName(String name) async {
    final clean = name.trim();
    customDeviceName = clean.isEmpty ? null : clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (customDeviceName == null) {
        await prefs.remove(_kDeviceNameKey);
      } else {
        await prefs.setString(_kDeviceNameKey, customDeviceName!);
      }
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: save device name');
    }
    _lastReportSignature = null; // report the new name at the next sync
    notifyListeners();
    unawaited(syncNow());
  }

  static String get _deviceLabel {
    switch (clientPlatform) {
      case 'android':
        return 'Android phone';
      case 'ios':
        return 'iPhone';
      case 'windows':
        return 'Windows PC';
      case 'macos':
        return 'Mac';
      case 'linux':
        return 'Linux PC';
      default:
        return 'Device';
    }
  }

  /// The name shown for this phone when the user has not named it.
  Future<String> automaticDeviceName() async {
    final repo = Repository.instance;
    final localBiz = repo.session.businessId;
    final series = localBiz == null ? null : await repo.invoiceSeriesCode(localBiz);
    return series == null ? _deviceLabel : '$_deviceLabel (bill series ${series.isEmpty ? 'main' : series})';
  }

  Future<void> _refreshQueueHealth() async {
    try {
      final localBiz = Repository.instance.session.businessId;
      queueHealth = await Repository.instance.syncQueueHealth(
        businessId: localBiz,
        stuckAfterAttempts: stuckAfterAttempts,
      );
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: queue health');
    }
  }

  /// Sends this phone's state when it changed, or every [reportEvery] while
  /// the app is open (so the server can tell "went offline" from "still here").
  Future<void> _reportStatus(String cloudBizId, {required String appState, bool force = false}) async {
    try {
      await _refreshQueueHealth();
      final h = queueHealth;
      final name = customDeviceName ?? await automaticDeviceName();
      final signature = '$appState|${h.waiting}|${h.stuck}|${h.oldestWaitingAt}|${h.lastError}|$name';
      final now = DateTime.now();
      if (!force &&
          signature == _lastReportSignature &&
          _lastReportAt != null &&
          now.difference(_lastReportAt!) < reportEvery) {
        return;
      }
      final ok = await _service.reportDeviceStatus(cloudBizId, {
        'deviceId': await Repository.instance.syncDeviceId(),
        'deviceName': name,
        'platform': clientPlatform,
        'pendingCount': h.waiting,
        'failedCount': h.stuck,
        'lastError': h.lastError,
        'oldestPendingAt': h.oldestWaitingAt?.toUtc().toIso8601String(),
        'appState': appState,
        'lastSyncAt': lastSyncedAt?.toUtc().toIso8601String(),
      });
      if (ok) {
        _lastReportSignature = signature;
        _lastReportAt = now;
      }
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: device status');
    }
  }

  /// Every phone of the business, for the "This business's devices" list.
  Future<List<OtherDevice>?> allDevices() async {
    final localBiz = Repository.instance.session.businessId;
    if (localBiz == null) return null;
    final cloudBizId = await Repository.instance.cloudBusinessIdFor(localBiz);
    if (cloudBizId == null) return null;
    final list = await _service.devices(cloudBizId);
    if (list == null) return null;
    final me = await Repository.instance.syncDeviceId();
    return [for (final d in list) OtherDevice.fromJson(d, isThisDevice: d['deviceId'] == me)];
  }

  /// The app went to the background: a quick "closed" report first (Android
  /// may stop the app within seconds), then anything still being saved goes up.
  Future<void> onAppPaused() async {
    final token = Repository.instance.session.token;
    if (token == null || token.isEmpty) return;
    final reportTo = _reportBusinessId;
    _inBackground = true;
    _live.stop();
    if (reportTo != null && isOnline) await _reportStatus(reportTo, appState: 'background', force: true);
    await syncNow();
  }

  /// Back in the app: bring in what changed meanwhile.
  void onAppResumed() {
    _inBackground = false;
    final token = Repository.instance.session.token;
    if (token == null || token.isEmpty) return;
    unawaited(syncNow());
  }

  /// Asks the server for this phone's own bill series right after sign-in
  /// (always online), before any bill is made, so a second phone never starts
  /// in the main series. Quick; does nothing on plans without sync.
  Future<void> ensureInvoiceSeries() async {
    try {
      if (!SubscriptionService.instance.canAccessMultiDeviceSync) return;
      final repo = Repository.instance;
      final session = repo.session;
      final token = session.token;
      final localBiz = session.businessId;
      if (token == null || token.isEmpty || localBiz == null) return;
      if (await repo.invoiceSeriesCode(localBiz) != null) return;
      apiClient.setToken(token);
      final cloudBizId = await _cloudBusinessFor(localBiz, session);
      if (cloudBizId == null) return;
      final code = await _service
          .invoiceSeries(cloudBizId, await repo.syncDeviceId())
          .timeout(const Duration(seconds: 8), onTimeout: () => null);
      if (code != null) {
        await repo.setInvoiceSeriesCode(localBiz, code);
        _seriesAsked.add(localBiz);
      }
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: bill series at sign-in');
    }
  }

  @override
  void dispose() {
    stopAutoSync();
    super.dispose();
  }
}

/// A phone of the business, as last reported to the server.
class OtherDevice {
  const OtherDevice({
    required this.deviceId,
    required this.name,
    required this.state,
    required this.pendingCount,
    this.failedCount = 0,
    this.lastError,
    this.lastSeenAt,
    this.lastSyncAt,
    this.oldestPendingAt,
    this.isThisDevice = false,
  });

  factory OtherDevice.fromJson(Map<String, dynamic> j, {bool isThisDevice = false}) => OtherDevice(
        deviceId: j['deviceId']?.toString() ?? '',
        name: (j['deviceName']?.toString().trim().isNotEmpty ?? false) ? j['deviceName'].toString() : 'Another phone',
        state: j['state']?.toString() ?? 'offline',
        pendingCount: (j['pendingCount'] as num?)?.toInt() ?? 0,
        failedCount: (j['failedCount'] as num?)?.toInt() ?? 0,
        lastError: j['lastError']?.toString(),
        lastSeenAt: DateTime.tryParse(j['lastSeenAt']?.toString() ?? '')?.toLocal(),
        lastSyncAt: DateTime.tryParse(j['lastSyncAt']?.toString() ?? '')?.toLocal(),
        oldestPendingAt: DateTime.tryParse(j['oldestPendingAt']?.toString() ?? '')?.toLocal(),
        isThisDevice: isThisDevice,
      );

  final String deviceId;
  final String name;
  /// 'waiting' (has changes to upload), 'error' (changes the server refused),
  /// 'offline' (went quiet while open) or 'synced'.
  final String state;
  final int pendingCount;
  final int failedCount;
  final String? lastError;
  final DateTime? lastSeenAt;
  final DateTime? lastSyncAt;
  final DateTime? oldestPendingAt;
  final bool isThisDevice;
}

/// This phone's upload queue: changes waiting for the internet, and changes
/// the server keeps refusing ("stuck").
class SyncQueueHealth {
  const SyncQueueHealth({this.waiting = 0, this.stuck = 0, this.oldestWaitingAt, this.lastError});

  final int waiting;
  final int stuck;
  final DateTime? oldestWaitingAt;
  final String? lastError;
}

/// What happened when a saved record was sent to the cloud.
enum CloudSaveOutcome { saved, refused, slow }

class CloudSaveResult {
  const CloudSaveResult(this.outcome, [this.message]);
  final CloudSaveOutcome outcome;

  /// Why the server refused it (refused only).
  final String? message;
  bool get isPlanLimit => SyncEngine.isPlanLimitError(message);
}

/// Steps of one sync, shown by the sync screen.
enum SyncPhase { idle, connecting, uploading, downloading, done, failed }
