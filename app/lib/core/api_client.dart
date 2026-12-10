import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'auth_service.dart';
import 'client_platform.dart';
import 'error_reporter.dart';
import 'secure_store.dart';

class ApiClient {
  static const String defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://api.billket.com',
  );

  // Not final so tests can put a client with a fake network in its place.
  static ApiClient instance = ApiClient();

  ApiClient({String? baseUrl, http.Client? client})
      : _explicitBaseUrl = baseUrl != null,
        _client = client ?? http.Client(),
        _ownBaseUrl = _sanitizeUrl(baseUrl ?? _cachedBaseUrl ?? defaultBaseUrl) {
    _ready = _loadBaseUrl();
  }

  final http.Client _client;

  /// This app run's id, sent with every request, so the live-updates signal for a
  /// change this phone made itself is not sent back to it.
  static final String liveClientId = _newLiveClientId();

  static String _newLiveClientId() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final r = Random.secure();
    return 'app-${List.generate(20, (_) => chars[r.nextInt(chars.length)]).join()}';
  }

  static const String _kBaseUrlKey = 'api.base_url';
  static String? _cachedBaseUrl;
  final bool _explicitBaseUrl;
  String _ownBaseUrl;

  /// The address in use. Every app-wide client shares one address, so when
  /// one of them moves back to the built-in server (see [ping]) all follow.
  String get _baseUrl => _explicitBaseUrl ? _ownBaseUrl : (_cachedBaseUrl ?? _ownBaseUrl);
  set _baseUrl(String value) {
    _ownBaseUrl = value;
    if (!_explicitBaseUrl) _cachedBaseUrl = value;
  }

  String? _token;
  String? _businessId;
  Future<void>? _ready;

  String get baseUrl => _baseUrl;

  /// Server addresses that earlier app builds used as their built-in default.
  /// 43.204.237.49 stopped working on 2026-12-02 when the EC2 instance was
  /// restarted and got a new public IP. Phones saved these, so a new build
  /// must move them to its own default or they could never reconnect.
  static const Set<String> legacyDefaultBaseUrls = {
    'http://43.204.237.49',
    'http://43.204.237.49:80',
    'http://43.204.237.49:4000',
    // Unencrypted address used until app 1.0.20 (Dec 2026). From 1.0.21 the
    // app talks to the server only over HTTPS at api.billket.com.
    'http://13.234.99.66',
    'http://13.234.99.66:80',
    'http://13.234.99.66:4000',
  };

  /// Returns the address to use for a saved [saved] URL. A saved legacy
  /// built-in default is replaced by this build's [builtInDefault]; any
  /// address the user typed themselves is kept unchanged.
  static String upgradeSavedBaseUrl(String saved, String builtInDefault) {
    final clean = _sanitizeUrl(saved);
    final target = _sanitizeUrl(builtInDefault);
    if (legacyDefaultBaseUrls.contains(clean) &&
        target.isNotEmpty &&
        !legacyDefaultBaseUrls.contains(target) &&
        clean != target) {
      return target;
    }
    return clean;
  }

  static String _sanitizeUrl(String url) {
    final trimmed = url.trim();
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  Future<void> ensureReady() async {
    await (_ready ??= _loadBaseUrl());
  }

  Future<void> _loadBaseUrl() async {
    if (_explicitBaseUrl) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kBaseUrlKey);
      if (saved != null && saved.trim().isNotEmpty) {
        final clean = upgradeSavedBaseUrl(saved, defaultBaseUrl);
        if (clean != _sanitizeUrl(saved)) {
          await prefs.setString(_kBaseUrlKey, clean);
        }
        _baseUrl = clean;
        _cachedBaseUrl = clean;
      }
    } catch (e) { ErrorReporter.report(e, where: 'Server address: read'); }
  }

  Future<void> setBaseUrl(String url) async {
    final clean = _sanitizeUrl(url);
    if (clean.isNotEmpty) {
      _baseUrl = clean;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kBaseUrlKey, clean);
      } catch (e) { ErrorReporter.report(e, where: 'Server address: save'); }
    }
  }

  void setToken(String? token) {
    if (token == 'null' || token == 'undefined' || (token?.trim().isEmpty ?? true)) {
      _token = null;
    } else {
      _token = token!.trim();
    }
  }
  void setBusinessId(String? businessId) => _businessId = businessId;
  void clearToken() => _token = null;
  String? get token => _token;
  bool get hasAuth => _token != null && _token!.isNotEmpty;

  bool _isRefreshing = false;
  void Function(String newToken)? onTokenRefreshed;
  /// Called (once per rejection) when the server definitively refuses the
  /// saved login, e.g. after the signing secret changed. Shared by every
  /// ApiClient instance (the sync engine uses its own instance).
  static void Function()? onAuthExpired;

  /// Set when the server signed this phone out for a reason worth telling
  /// the user; the sign-in screen shows it once and clears it.
  static String? lastSignOutReason;

  Future<String?> refreshToken() async {
    if (_isRefreshing) return null;
    final currentToken = _token;
    if (currentToken == null || currentToken.isEmpty || currentToken == 'null' || currentToken == 'undefined') {
      return null;
    }

    _isRefreshing = true;
    try {
      await ensureReady();
      final uri = Uri.parse('$_baseUrl/api/v1/auth/refresh');
      final res = await _client.post(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $currentToken',
        },
        body: jsonEncode({'token': currentToken}),
      ).timeout(const Duration(seconds: 10));

      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['token'] != null) {
          final newToken = decoded['token'].toString().trim();
          setToken(newToken);
          try {
            await SecureStore.instance.write('session.token', newToken);
          } catch (e) { ErrorReporter.report(e, where: 'Server connection: save new sign-in'); }
          onTokenRefreshed?.call(newToken);
          return newToken;
        }
      } else if (res.statusCode == 401) {
        // Why the server ended this session, shown on the sign-in screen
        // (e.g. "You signed in on another phone ..." on Free / Starter).
        try {
          final body = jsonDecode(res.body);
          if (body is Map && body['code'] == 'SIGNED_IN_ELSEWHERE' && body['error'] != null) {
            lastSignOutReason = body['error'].toString();
          }
        } catch (e) { ErrorReporter.note(e, where: 'Server connection: sign-out reason'); }
        ApiClient.onAuthExpired?.call();
      }
    } catch (e) { ErrorReporter.report(e, where: 'Server connection: renew sign-in'); } finally {
      _isRefreshing = false;
    }
    return null;
  }

  Map<String, String> _headers({Map<String, String>? extra}) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'X-Client-Platform': clientPlatform,
      'X-Live-Client': liveClientId,
    };
    if (_token != null && _token!.isNotEmpty) {
      headers['Authorization'] = 'Bearer $_token';
    }
    if (_businessId != null && _businessId!.isNotEmpty) {
      headers['X-Business-Id'] = _businessId!;
    }
    if (extra != null) headers.addAll(extra);
    return headers;
  }

  Future<bool> _healthy(String base) async {
    try {
      final res = await _client.get(Uri.parse('$base/health')).timeout(const Duration(seconds: 8));
      // "Too many requests" (429) still means the internet and the server are
      // there (many shops can share one mobile-network address). A 503 here
      // means the server is down or restarting: /health is never "busy".
      return res.statusCode == 200 || res.statusCode == 429;
    } catch (_) {
      return false;
    }
  }

  /// Is the server reachable? Tries twice (mobile networks drop single
  /// requests). If a different address was saved on this phone (typed in by
  /// hand, or left over from an old build) and it does not answer while the
  /// built-in server does, the phone moves back to the built-in server so it
  /// can never stay stuck on a wrong address.
  Future<bool> ping() async {
    await ensureReady();
    if (await _healthy(_baseUrl)) return true;
    await Future<void>.delayed(const Duration(seconds: 2));
    if (await _healthy(_baseUrl)) return true;
    if (_explicitBaseUrl) return false;
    final builtIn = _sanitizeUrl(defaultBaseUrl);
    if (builtIn.isNotEmpty && builtIn != _baseUrl && await _healthy(builtIn)) {
      await setBaseUrl(builtIn);
      return true;
    }
    return false;
  }

  DateTime? _coolDownUntil;

  /// While the server has asked this phone to slow down (HTTP 429), how long
  /// is left. Background sync skips its turn during this time.
  Duration? get rateLimitedFor {
    final until = _coolDownUntil;
    if (until == null) return null;
    final left = until.difference(DateTime.now());
    return left.isNegative ? null : left;
  }

  /// Seconds the server asked us to wait (Retry-After), capped at 5 minutes.
  static int retryAfterSeconds(http.Response res) {
    final v = int.tryParse(res.headers['retry-after'] ?? '') ?? 30;
    return v.clamp(1, 300);
  }

  /// 429 (too many requests) or 503 with Retry-After (server busy): the
  /// server asked this phone to wait.
  static bool askedToWait(http.Response res) =>
      res.statusCode == 429 || (res.statusCode == 503 && res.headers['retry-after'] != null);

  void _noteRateLimit(http.Response res) {
    if (askedToWait(res)) {
      _coolDownUntil = DateTime.now().add(Duration(seconds: retryAfterSeconds(res)));
    }
  }

  String _errorFromResponse(http.Response res, String fallback) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map && decoded['error'] != null) {
        return decoded['error'].toString();
      }
    } catch (e) { ErrorReporter.note(e, where: 'Server connection: error text'); }
    if (res.statusCode == 429) {
      return 'Too many requests. Please wait ${retryAfterSeconds(res)} seconds and try again.';
    }
    if (res.statusCode == 502) {
      return 'Cloud server is starting up or restarting (502 Bad Gateway). Please try again in a moment.';
    }
    if (res.statusCode == 504) {
      return 'Cloud server request timed out (504 Gateway Timeout). Please try again.';
    }
    if (res.statusCode == 503) {
      return 'Cloud server is temporarily unavailable (503 Service Unavailable). Please try again shortly.';
    }
    return '$fallback (HTTP ${res.statusCode})';
  }

  AuthSessionResult _parseAuth(http.Response res, String fallback) {
    if (res.statusCode >= 200 && res.statusCode < 300) {
      final decoded = jsonDecode(res.body);
      if (decoded is! Map) {
        throw Exception(fallback);
      }
      final result = AuthSessionResult.fromMap(Map<String, dynamic>.from(decoded));
      setToken(result.token);
      if (result.businessId != null) {
        setBusinessId(result.businessId);
      }
      return result;
    }
    throw Exception(_errorFromResponse(res, fallback));
  }

  Future<http.Response> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await ensureReady();
    final effectiveHeaders = _headers(extra: headers);
    if (token != null && token.isNotEmpty) {
      effectiveHeaders['Authorization'] = 'Bearer $token';
    }
    final uri = Uri.parse('$_baseUrl$path');
    var response = await _client
        .post(uri, headers: effectiveHeaders, body: jsonEncode(body))
        .timeout(timeout);

    if (response.statusCode == 401 && _token != null && _token!.isNotEmpty && !path.startsWith('/api/v1/auth/')) {
      final newToken = await refreshToken();
      if (newToken != null) {
        effectiveHeaders['Authorization'] = 'Bearer $newToken';
        response = await _client
            .post(uri, headers: effectiveHeaders, body: jsonEncode(body))
            .timeout(timeout);
      }
    }
    _noteRateLimit(response);
    return response;
  }

  Future<http.Response> patch(
    String path,
    Map<String, dynamic> body, {
    String? token,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await ensureReady();
    final effectiveHeaders = _headers(extra: headers);
    if (token != null && token.isNotEmpty) {
      effectiveHeaders['Authorization'] = 'Bearer $token';
    }
    final uri = Uri.parse('$_baseUrl$path');
    var response = await _client
        .patch(uri, headers: effectiveHeaders, body: jsonEncode(body))
        .timeout(timeout);

    if (response.statusCode == 401 && _token != null && _token!.isNotEmpty && !path.startsWith('/api/v1/auth/')) {
      final newToken = await refreshToken();
      if (newToken != null) {
        effectiveHeaders['Authorization'] = 'Bearer $newToken';
        response = await _client
            .patch(uri, headers: effectiveHeaders, body: jsonEncode(body))
            .timeout(timeout);
      }
    }
    _noteRateLimit(response);
    return response;
  }

  Future<http.Response> put(
    String path,
    Map<String, dynamic> body, {
    String? token,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await ensureReady();
    final effectiveHeaders = _headers(extra: headers);
    if (token != null && token.isNotEmpty) {
      effectiveHeaders['Authorization'] = 'Bearer $token';
    }
    final uri = Uri.parse('$_baseUrl$path');
    var response = await _client
        .put(uri, headers: effectiveHeaders, body: jsonEncode(body))
        .timeout(timeout);

    if (response.statusCode == 401 && _token != null && _token!.isNotEmpty && !path.startsWith('/api/v1/auth/')) {
      final newToken = await refreshToken();
      if (newToken != null) {
        effectiveHeaders['Authorization'] = 'Bearer $newToken';
        response = await _client
            .put(uri, headers: effectiveHeaders, body: jsonEncode(body))
            .timeout(timeout);
      }
    }
    _noteRateLimit(response);
    return response;
  }

  Future<http.Response> get(
    String path, {
    String? token,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await ensureReady();
    final effectiveHeaders = _headers(extra: headers);
    if (token != null && token.isNotEmpty) {
      effectiveHeaders['Authorization'] = 'Bearer $token';
    }
    final uri = Uri.parse('$_baseUrl$path');
    // Reading is safe to repeat: a dropped connection or a brief server
    // restart (502/503/504) is retried twice with a short wait.
    late http.Response response;
    for (var attempt = 0;; attempt++) {
      try {
        response = await _client.get(uri, headers: effectiveHeaders).timeout(timeout);
        if (askedToWait(response)) {
          // Server asked to slow down: wait as told, once, if it is short.
          final wait = retryAfterSeconds(response);
          if (attempt >= 1 || wait > 10) break;
          await Future<void>.delayed(Duration(seconds: wait));
          continue;
        }
        final temporary = response.statusCode == 502 || response.statusCode == 503 || response.statusCode == 504;
        if (!temporary || attempt >= 2) break;
      } catch (e) {
        if (attempt >= 2) rethrow;
      }
      await Future<void>.delayed(Duration(seconds: attempt + 1));
    }

    if (response.statusCode == 401 && _token != null && _token!.isNotEmpty && !path.startsWith('/api/v1/auth/')) {
      final newToken = await refreshToken();
      if (newToken != null) {
        effectiveHeaders['Authorization'] = 'Bearer $newToken';
        response = await _client
            .get(uri, headers: effectiveHeaders)
            .timeout(timeout);
      }
    }
    _noteRateLimit(response);
    return response;
  }

  Future<http.Response> delete(
    String path, {
    String? token,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await ensureReady();
    final effectiveHeaders = _headers(extra: headers);
    if (token != null && token.isNotEmpty) {
      effectiveHeaders['Authorization'] = 'Bearer $token';
    }
    final uri = Uri.parse('$_baseUrl$path');
    var response = await _client
        .delete(uri, headers: effectiveHeaders)
        .timeout(timeout);

    if (response.statusCode == 401 && _token != null && _token!.isNotEmpty && !path.startsWith('/api/v1/auth/')) {
      final newToken = await refreshToken();
      if (newToken != null) {
        effectiveHeaders['Authorization'] = 'Bearer $newToken';
        response = await _client
            .delete(uri, headers: effectiveHeaders)
            .timeout(timeout);
      }
    }
    _noteRateLimit(response);
    return response;
  }

  Future<AuthSessionResult> loginWithGoogle({
    required String email,
    required String name,
    String? avatarUrl,
    String? idToken,
    String? businessName,
  }) async {
    final res = await post('/api/v1/auth/google', {
      'email': email,
      'name': name,
      if (avatarUrl != null) 'avatarUrl': avatarUrl,
      if (idToken != null) 'idToken': idToken,
      if (businessName != null) 'businessName': businessName,
    });
    return _parseAuth(res, 'Google authentication failed');
  }

  Future<AuthSessionResult> loginWithEmail({
    required String email,
    required String password,
  }) async {
    final res = await post('/api/v1/auth/login', {
      'email': email,
      'password': password,
    });
    return _parseAuth(res, 'Login failed');
  }

  Future<AuthSessionResult> registerWithEmail({
    required String name,
    required String email,
    required String password,
    String? businessName,
  }) async {
    final res = await post('/api/v1/auth/register', {
      'name': name,
      'email': email,
      'password': password,
      if (businessName != null && businessName.isNotEmpty)
        'businessName': businessName,
    });
    return _parseAuth(res, 'Registration failed');
  }

  Future<AuthSessionResult> loginWithPhone({
    required String phone,
    required String otp,
    String? sessionId,
    String? name,
  }) async {
    final res = await post('/api/v1/auth/phone/verify', {
      'phone': phone,
      'otp': otp,
      if (sessionId != null) 'sessionId': sessionId,
      if (name != null) 'name': name,
    });

    return _parseAuth(res, 'Phone verification failed');
  }

  Future<Map<String, dynamic>> requestPhoneOtp(String phone) async {
    final res = await post('/api/v1/auth/phone/otp', {'phone': phone});
    if (res.statusCode >= 200 && res.statusCode < 300) {
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (e) { ErrorReporter.note(e, where: 'Server connection: reply'); }
    }
    throw Exception(_errorFromResponse(res, 'Failed to send OTP'));
  }

  Future<Map<String, dynamic>> uploadBackup({
    required String base64Data,
    String? filename,
    String? checksum,
    String? deviceName,
    String? notes,
  }) async {
    final res = await post('/api/v1/backup/upload', {
      'base64Data': base64Data,
      if (filename != null) 'filename': filename,
      if (checksum != null) 'checksum': checksum,
      if (deviceName != null) 'deviceName': deviceName,
      if (notes != null) 'notes': notes,
    });
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    throw Exception(_errorFromResponse(res, 'Backup upload failed'));
  }

  Future<List<Map<String, dynamic>>> fetchBackups() async {
    final res = await get('/api/v1/backup/list');
    if (res.statusCode >= 200 && res.statusCode < 300) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final list = data['backups'] as List? ?? [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }
    return [];
  }

  Future<Map<String, dynamic>> downloadBackup(String backupId) async {
    final res = await get('/api/v1/backup/download/$backupId');
    if (res.statusCode >= 200 && res.statusCode < 300) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      return (data['backup'] as Map<String, dynamic>?) ?? {};
    }
    throw Exception('Failed to download backup');
  }

  Future<void> deleteBackup(String backupId) async {
    await ensureReady();
    final uri = Uri.parse('$_baseUrl/api/v1/backup/$backupId');
    await http.delete(uri, headers: _headers());
  }

  /// What deleting the signed-in owner account would remove.
  Future<Map<String, dynamic>> deletionPreview() async {
    final res = await get('/api/v1/auth/account/deletion-preview');
    final data = _decodeMap(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) return data;
    throw AccountDeletionException(
      code: data['code']?.toString() ?? 'PREVIEW_FAILED',
      message: data['error']?.toString() ?? 'Could not load your account (Status ${res.statusCode}).',
    );
  }

  /// Permanently deletes the signed-in owner account on the server. Needs a
  /// recent sign-in, or one proof: [otp]+[sessionId], [googleIdToken] or [password].
  /// Returns how many businesses were deleted. Throws [AccountDeletionException].
  Future<int> deleteAccount({String? otp, String? sessionId, String? googleIdToken, String? password}) async {
    await ensureReady();
    final request = http.Request('DELETE', Uri.parse('$_baseUrl/api/v1/auth/account'))
      ..headers.addAll(_headers())
      ..body = jsonEncode({
        'confirm': 'DELETE',
        if (otp != null && otp.isNotEmpty) 'otp': otp,
        if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
        if (googleIdToken != null && googleIdToken.isNotEmpty) 'googleIdToken': googleIdToken,
        if (password != null && password.isNotEmpty) 'password': password,
      });
    final res = await http.Response.fromStream(await _client.send(request).timeout(const Duration(seconds: 60)));
    final data = _decodeMap(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return (data['businessesDeleted'] as num?)?.toInt() ?? 0;
    }
    throw AccountDeletionException(
      code: data['code']?.toString() ?? 'DELETION_FAILED',
      message: data['error']?.toString() ?? 'Nothing was deleted (Status ${res.statusCode}). Please try again.',
      signInMethod: data['signInMethod']?.toString(),
    );
  }

  Map<String, dynamic> _decodeMap(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map<String, dynamic>) return data;
    } catch (e) { ErrorReporter.note(e, where: 'Server connection: error text'); }
    return <String, dynamic>{};
  }
}

/// Account deletion was refused or failed. Nothing was deleted.
class AccountDeletionException implements Exception {
  AccountDeletionException({required this.code, required this.message, this.signInMethod});
  final String code;
  final String message;
  /// phone, google or password: how the person must confirm it is them.
  final String? signInMethod;
  bool get needsConfirmation => code == 'REAUTH_REQUIRED';
  @override
  String toString() => message;
}
