import 'dart:convert';
import 'api_client.dart';
import 'models.dart';
import 'error_reporter.dart';

class SyncService {
  const SyncService(this._client);

  final ApiClient _client;
  ApiClient get client => _client;

  Future<bool> checkHealth() async {
    return await _client.ping();
  }

  String _normalizeOp(String raw) {
    if (raw == 'update' || raw.isEmpty) return 'upsert';
    return raw;
  }

  /// The record's global uid when it has one. Local ids are only unique on this
  /// phone, so the server must never use them to identify a record.
  String _entityKey(SyncRecord record) {
    final payload = record.payload;
    if (payload != null && payload.startsWith('{')) {
      try {
        final decoded = jsonDecode(payload);
        if (decoded is Map) {
          final uid = decoded['uid'];
          if (uid is String && uid.isNotEmpty) return uid;
        }
      } catch (e) { ErrorReporter.note(e, where: 'Sync: read uid'); }
    }
    return record.entityId.toString();
  }

  Future<void> push(SyncRecord record, {String? cloudBusinessId}) async {
    final businessId = cloudBusinessId ?? record.businessId?.toString() ?? '1';
    final response = await _client.post('/api/v1/sync/push', {
      'businessId': businessId,
      'entity': record.entity,
      'entityId': _entityKey(record),
      'op': _normalizeOp(record.op),
      'payload': record.payload,
      'idempotencyKey': record.idempotencyKey,
    });

    if (response.statusCode >= 400) {
      try {
        final body = jsonDecode(response.body);
        throw Exception(body['error'] ?? 'Sync push failed with status ${response.statusCode}');
      } catch (e) {
        if (e is Exception) rethrow;
        throw Exception('Sync push failed with status ${response.statusCode}');
      }
    }
  }

  Future<void> pushBatch(List<SyncRecord> records, {String? cloudBusinessId}) async {
    if (records.isEmpty) return;
    if (records.length == 1) {
      await push(records.first, cloudBusinessId: cloudBusinessId);
      return;
    }

    final payload = {
      'items': records
          .map((r) => {
                'businessId': cloudBusinessId ?? r.businessId?.toString() ?? '1',
                'entity': r.entity,
                'entityId': _entityKey(r),
                'op': _normalizeOp(r.op),
                'payload': r.payload,
                'idempotencyKey': r.idempotencyKey,
              })
          .toList(),
    };

    final response = await _client.post('/api/v1/sync/push', payload);
    if (response.statusCode >= 400) {
      try {
        final body = jsonDecode(response.body);
        throw Exception(body['error'] ?? 'Batch sync push failed with status ${response.statusCode}');
      } catch (e) {
        if (e is Exception) rethrow;
        throw Exception('Batch sync push failed with status ${response.statusCode}');
      }
    }
  }


  /// This phone's invoice series letter ('' = plain series). Null when the
  /// server cannot answer yet (offline, or a server without this feature).
  Future<String?> invoiceSeries(dynamic businessId, String deviceId) async {
    try {
      final response = await _client.post(
        '/api/v1/sync/invoice-series',
        {'deviceId': deviceId},
        headers: {'X-Business-Id': businessId.toString()},
      );
      if (response.statusCode != 200) return null;
      final code = (jsonDecode(response.body) as Map)['code'];
      return code is String ? code : null;
    } catch (_) {
      return null;
    }
  }

  /// Reserves the next bill number in the business-wide series. The server
  /// hands numbers out one at a time, so two phones (or a phone and the web)
  /// can never get the same one. Null when the server cannot answer.
  Future<String?> nextInvoiceNumber(dynamic businessId, String prefix) async {
    try {
      final response = await _client.post(
        '/api/v1/invoice-numbers/next',
        {'prefix': prefix},
        headers: {'X-Business-Id': businessId.toString()},
        timeout: const Duration(seconds: 8),
      );
      if (response.statusCode != 200) return null;
      final number = (jsonDecode(response.body) as Map)['number'];
      return number is String && number.isNotEmpty ? number : null;
    } catch (_) {
      return null;
    }
  }

  /// The number the next bill will most likely get (nothing is reserved).
  Future<String?> peekInvoiceNumber(dynamic businessId, String prefix) async {
    try {
      final response = await _client.get(
        '/api/v1/invoice-numbers/peek?prefix=${Uri.encodeQueryComponent(prefix)}',
        headers: {'X-Business-Id': businessId.toString()},
        timeout: const Duration(seconds: 5),
      );
      if (response.statusCode != 200) return null;
      final number = (jsonDecode(response.body) as Map)['number'];
      return number is String && number.isNotEmpty ? number : null;
    } catch (_) {
      return null;
    }
  }

  /// Whether a number typed by hand is free on every device. Null when the
  /// server cannot answer.
  Future<bool?> invoiceNumberAvailable(dynamic businessId, String number) async {
    try {
      final response = await _client.get(
        '/api/v1/invoice-numbers/check?number=${Uri.encodeQueryComponent(number)}',
        headers: {'X-Business-Id': businessId.toString()},
        timeout: const Duration(seconds: 6),
      );
      if (response.statusCode != 200) return null;
      final available = (jsonDecode(response.body) as Map)['available'];
      return available is bool ? available : null;
    } catch (_) {
      return null;
    }
  }

  /// Tells the server how many changes this phone still has to upload, so the
  /// web and other phones can ask for it to be connected. Best effort.
  Future<bool> reportDeviceStatus(dynamic businessId, Map<String, dynamic> status) async {
    try {
      final response = await _client.post(
        '/api/v1/sync/device-status',
        status,
        headers: {'X-Business-Id': businessId.toString()},
        timeout: const Duration(seconds: 8),
      );
      return response.statusCode == 200;
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: report device status');
      return false;
    }
  }

  /// Phones of this business with their last known sync state; null when the
  /// server cannot answer (offline, or an older server).
  Future<List<Map<String, dynamic>>?> devices(dynamic businessId) async {
    try {
      final response = await _client.get(
        '/api/v1/sync/devices',
        headers: {'X-Business-Id': businessId.toString()},
      );
      if (response.statusCode != 200) return null;
      final list = (jsonDecode(response.body) as Map)['devices'];
      if (list is! List) return null;
      return list.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (e) {
      ErrorReporter.note(e, where: 'Sync: list devices');
      return null;
    }
  }

  Future<Map<String, dynamic>> pull(dynamic businessId, {String? since, int limit = 100}) async {
    final query = since != null && since.isNotEmpty ? '?since=$since&limit=$limit' : '?limit=$limit';
    final response = await _client.get(
      '/api/v1/sync/pull$query',
      headers: {'X-Business-Id': businessId.toString()},
    );

    if (response.statusCode >= 400) {
      try {
        final body = jsonDecode(response.body);
        throw Exception(body['error'] ?? 'Sync pull failed with status ${response.statusCode}');
      } catch (e) {
        if (e is Exception) rethrow;
        throw Exception('Sync pull failed with status ${response.statusCode}');
      }
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return {
      'changes': (data['changes'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? <Map<String, dynamic>>[],
      'serverTime': data['serverTime'] as String?,
      // Older servers do not send hasMore; a full page then means "maybe more".
      'hasMore': data['hasMore'] as bool?,
    };
  }
}
