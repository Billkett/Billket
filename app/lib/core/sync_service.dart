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
