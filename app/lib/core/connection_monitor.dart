import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../sync/sync_engine.dart';

/// Billket works online only. This watches the connection and decides when the
/// "No internet" screen covers the app:
///  - the phone loses Wi-Fi / mobile data (reported instantly by the system), or
///  - Billket Cloud cannot be reached (checked on every network change, and
///    whenever a save fails to upload).
/// While offline it checks again every few seconds and lets the app back in as
/// soon as the cloud answers. While online it does not poll (server load).
///
/// It must not show the screen when the internet is actually fine. So the
/// automatic triggers (network change, a failed upload) never decide on one
/// signal: Android reports "no network" for a moment when it switches between
/// Wi-Fi and mobile data or wakes from sleep, and the first request after a
/// switch often fails. Those triggers wait for the network to settle, and a
/// failed check is confirmed by a second one a few seconds later before the
/// screen is shown.
class ConnectionMonitor extends ChangeNotifier {
  ConnectionMonitor._();
  static final ConnectionMonitor instance = ConnectionMonitor._();

  /// False only once a check has actually failed: the app never starts behind
  /// the screen just because nothing has been checked yet.
  bool online = true;

  /// A check is running (the screen shows "Checking…").
  bool checking = false;

  /// When the app went offline (to show "Reconnecting for 12 s").
  DateTime? offlineSince;

  /// The phone itself reports no Wi-Fi / mobile data. When false while
  /// offline, the phone has a network but Billket does not answer (the
  /// internet or Billket's server is down), and the screen says so instead
  /// of blaming the phone.
  bool noNetwork = false;

  StreamSubscription<List<ConnectivityResult>>? _sub;
  AppLifecycleListener? _lifecycle;
  Timer? _retry;
  Timer? _settle;
  bool _started = false;
  int _attempt = 0;
  bool _lastSyncOnline = true;

  /// Overridable in tests.
  @visibleForTesting
  Future<bool> Function() reachCloud = () => SyncEngine.instance.checkConnectivity();

  /// How long to let the network settle after a change, and how long to wait
  /// before confirming a failed check. Overridable in tests.
  @visibleForTesting
  Duration settleDelay = const Duration(seconds: 2);
  @visibleForTesting
  Duration confirmDelay = const Duration(seconds: 3);

  void start() {
    if (_started) return;
    _started = true;
    try {
      _sub = Connectivity().onConnectivityChanged.listen(_onNetwork, onError: (_) {});
      // Starting without any network: say "No internet" rather than "Can't reach Billket".
      unawaited(Connectivity().checkConnectivity().then((r) {
        noNetwork = r.isEmpty || r.every((x) => x == ConnectivityResult.none);
        notifyListeners();
      }).catchError((_) {}));
    } catch (_) {
      // Plugin missing (tests, desktop without it): rely on cloud checks only.
    }
    SyncEngine.instance.addListener(_onSync);
    try {
      // Coming back to the app: if it was showing "No internet", look again at
      // once instead of waiting for the next retry.
      _lifecycle = AppLifecycleListener(onResume: () {
        if (!online) unawaited(check());
      });
    } catch (_) {}
    unawaited(check(confirm: true));
  }

  void _onNetwork(List<ConnectivityResult> results) {
    noNetwork = results.isEmpty || results.every((r) => r == ConnectivityResult.none);
    // "No network" is often only the moment of switching networks; a new
    // network needs a moment before its first request works. Either way, let
    // it settle and then ask the cloud itself.
    _settle?.cancel();
    _settle = Timer(settleDelay, () => unawaited(check(confirm: true)));
  }

  /// A failed upload / sync that looks like a lost connection: verify now.
  void _onSync() {
    final syncOnline = SyncEngine.instance.isOnline;
    if (_lastSyncOnline && !syncOnline && online && !checking) unawaited(check(confirm: true));
    _lastSyncOnline = syncOnline;
  }

  Future<bool> _reach() async {
    try {
      return await reachCloud();
    } catch (_) {
      return false;
    }
  }

  /// Asks Billket Cloud whether it can be reached. Returns the result.
  /// With [confirm] (automatic checks while the app is online), one failed
  /// attempt is not enough: it asks again after [confirmDelay] first.
  Future<bool> check({bool confirm = false}) async {
    if (checking) return online;
    checking = true;
    notifyListeners();
    var ok = await _reach();
    if (!ok && confirm && online) {
      await Future<void>.delayed(confirmDelay);
      ok = await _reach();
    }
    checking = false;
    if (ok) {
      _goOnline();
    } else {
      _goOffline();
    }
    return ok;
  }

  void _goOffline() {
    online = false;
    offlineSince ??= DateTime.now();
    _scheduleRetry();
    notifyListeners();
  }

  void _goOnline() {
    final wasOffline = !online;
    online = true;
    offlineSince = null;
    _attempt = 0;
    _retry?.cancel();
    _retry = null;
    notifyListeners();
    if (wasOffline) {
      // Back online: upload anything that was mid-save and bring in changes.
      unawaited(SyncEngine.instance.syncNow());
    }
  }

  void _scheduleRetry() {
    _retry?.cancel();
    _attempt++;
    // Quick at first (a network switch takes seconds), then backing off to
    // every 30 s so a long outage does not drain the battery: 3, 3, 3, 6, 12, 24, 30…
    // A network change, coming back to the app or "Try again" checks at once.
    final seconds = _attempt <= 3 ? 3 : (3 * (1 << (_attempt - 3))).clamp(3, 30);
    _retry = Timer(Duration(seconds: seconds), () => unawaited(check()));
  }

  @visibleForTesting
  void resetForTest() {
    _retry?.cancel();
    _retry = null;
    _settle?.cancel();
    _settle = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    _sub?.cancel();
    _sub = null;
    if (_started) SyncEngine.instance.removeListener(_onSync);
    _started = false;
    online = true;
    checking = false;
    offlineSince = null;
    noNetwork = false;
    _attempt = 0;
  }

  @override
  void dispose() {
    _retry?.cancel();
    _settle?.cancel();
    _lifecycle?.dispose();
    _sub?.cancel();
    super.dispose();
  }
}
