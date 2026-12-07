import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'error_reporter.dart';

/// Encrypted storage for sign-in, PIN, role and plan (Android Keystore /
/// iOS Keychain). Values are read once at start into memory, so reads stay
/// synchronous for the rest of the app.
///
/// Values saved by older versions in plain preferences are moved here on the
/// first start and then removed from the plain file.
class SecureStore {
  SecureStore._();
  static final SecureStore instance = SecureStore._();

  /// Keys that used to live in plain preferences.
  static const migratedKeys = <String>[
    'session.token',
    'session.pin',
    'session.gstnApiKey',
    'session.roleCode',
    'session.currentRole',
    'session.staffPermissions',
    'subscription.tier',
    'subscription.expires_at',
    'subscription.status',
  ];

  FlutterSecureStorage _storage = const FlutterSecureStorage();
  final Map<String, String> _cache = {};
  bool _loaded = false;

  bool get isLoaded => _loaded;

  /// Reads everything into memory and moves old plain values over.
  Future<void> load([SharedPreferences? prefs]) async {
    if (_loaded) return;
    try {
      _cache.addAll(await _storage.readAll());
    } catch (e) {
      ErrorReporter.report(e, where: 'Secure storage: read');
    }
    prefs ??= await SharedPreferences.getInstance();
    for (final key in migratedKeys) {
      final plain = prefs.get(key);
      if (plain == null) continue;
      final value = plain.toString();
      if (!_cache.containsKey(key)) {
        final ok = await _write(key, value);
        if (!ok) continue; // keep the plain copy rather than lose a sign-in
      }
      await prefs.remove(key);
    }
    _loaded = true;
  }

  String? read(String key) => _cache[key];

  Future<void> write(String key, String value) async {
    _cache[key] = value;
    await _write(key, value);
  }

  Future<bool> _write(String key, String value) async {
    _cache[key] = value;
    try {
      await _storage.write(key: key, value: value);
      return true;
    } catch (e) {
      ErrorReporter.report(e, where: 'Secure storage: save');
      return false;
    }
  }

  Future<void> delete(String key) async {
    _cache.remove(key);
    try {
      await _storage.delete(key: key);
    } catch (e) {
      ErrorReporter.report(e, where: 'Secure storage: delete');
    }
  }

  Future<void> deleteAll() async {
    _cache.clear();
    try {
      await _storage.deleteAll();
    } catch (e) {
      ErrorReporter.report(e, where: 'Secure storage: clear');
    }
  }

  /// Tests: start empty with the plugin's in-memory fake.
  static void resetForTesting([Map<String, String> values = const {}]) {
    // ignore: invalid_use_of_visible_for_testing_member
    FlutterSecureStorage.setMockInitialValues(Map.of(values));
    instance
      .._storage = const FlutterSecureStorage()
      .._cache.clear()
      .._loaded = false;
  }
}
