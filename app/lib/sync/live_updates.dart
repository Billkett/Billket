import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// One message from the server's live-updates stream.
class LiveMessage {
  const LiveMessage(this.event, this.data);
  final String event;
  final Map<String, dynamic> data;
}

/// Reads Server-Sent Events from text chunks as they arrive (a message may be
/// split across chunks, or several may come in one).
class SseParser {
  String _buffer = '';

  List<LiveMessage> add(String chunk) {
    _buffer += chunk.replaceAll('\r\n', '\n');
    final out = <LiveMessage>[];
    for (;;) {
      final end = _buffer.indexOf('\n\n');
      if (end < 0) break;
      final block = _buffer.substring(0, end);
      _buffer = _buffer.substring(end + 2);
      var event = 'message';
      final data = StringBuffer();
      for (final line in block.split('\n')) {
        if (line.startsWith(':')) continue; // keep-alive ping
        if (line.startsWith('event:')) event = line.substring(6).trim();
        if (line.startsWith('data:')) data.write(line.substring(5).trim());
      }
      if (data.isEmpty) continue;
      try {
        final decoded = jsonDecode(data.toString());
        if (decoded is Map<String, dynamic>) out.add(LiveMessage(event, decoded));
      } catch (_) {
        // Not JSON: not one of ours.
      }
    }
    return out;
  }
}

/// Keeps a live connection to the server while the app is open, so a change made
/// on another phone or on the web shows up here within a second instead of at the
/// next scheduled refresh. It only hears "something changed"; the sync engine then
/// fetches the changes as usual. Reconnects by itself, waiting longer each time.
class LiveUpdates {
  LiveUpdates({required this.onChanges, required this.clientId, http.Client Function()? clientFactory})
      : _clientFactory = clientFactory ?? http.Client.new;

  /// Called when another device changed this business's data.
  final VoidCallback onChanges;

  /// This app run's id: signals for its own changes are ignored.
  final String clientId;

  final http.Client Function() _clientFactory;
  http.Client? _client;
  StreamSubscription<String>? _sub;
  Timer? _retry;
  int _failures = 0;
  bool _running = false;
  bool connected = false;
  String? _key;

  /// Starts (or keeps) a connection for this server, sign-in and business.
  void ensure({required String baseUrl, required String token, required String businessId}) {
    final key = '$baseUrl|$token|$businessId';
    if (_running && _key == key) return;
    stop();
    _running = true;
    _key = key;
    _failures = 0;
    _connect(baseUrl, token, businessId);
  }

  void stop() {
    _running = false;
    _key = null;
    connected = false;
    _retry?.cancel();
    _retry = null;
    _sub?.cancel();
    _sub = null;
    _client?.close();
    _client = null;
  }

  Future<void> _connect(String baseUrl, String token, String businessId) async {
    if (!_running) return;
    final client = _clientFactory();
    _client = client;
    try {
      final req = http.Request('GET', Uri.parse('$baseUrl/api/v1/sync/live'))
        ..headers.addAll({
          'Accept': 'text/event-stream',
          'Authorization': 'Bearer $token',
          'X-Business-Id': businessId,
          'X-Live-Client': clientId,
        });
      final res = await client.send(req).timeout(const Duration(seconds: 20));
      if (!_running || !identical(client, _client)) {
        client.close();
        return;
      }
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        // Signed out or no access: wait longer; the next sync restarts it with a fresh sign-in.
        _scheduleRetry(baseUrl, token, businessId, slow: res.statusCode == 401 || res.statusCode == 400);
        return;
      }
      final parser = SseParser();
      _sub = res.stream.transform(utf8.decoder).listen(
        (chunk) {
          for (final m in parser.add(chunk)) {
            if (m.event == 'ready') {
              connected = true;
              _failures = 0;
            } else if (m.event == 'changes' && m.data['source'] != clientId) {
              onChanges();
            }
          }
        },
        onError: (_) => _lost(baseUrl, token, businessId),
        onDone: () => _lost(baseUrl, token, businessId),
        cancelOnError: true,
      );
    } catch (_) {
      if (identical(client, _client)) _scheduleRetry(baseUrl, token, businessId);
    }
  }

  void _lost(String baseUrl, String token, String businessId) {
    connected = false;
    if (!_running) return;
    // A connection the server closed after a long while is normal: reconnect quickly.
    _scheduleRetry(baseUrl, token, businessId);
  }

  void _scheduleRetry(String baseUrl, String token, String businessId, {bool slow = false}) {
    connected = false;
    if (!_running) return;
    _client?.close();
    _client = null;
    _failures++;
    final seconds = slow ? 60 : min(30, 1 << min(_failures, 5));
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), () => _connect(baseUrl, token, businessId));
  }
}
