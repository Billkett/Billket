import 'package:billket/core/api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a 429 from the server starts a cool-down; no instant retry storm', () async {
    SharedPreferences.setMockInitialValues({});
    var calls = 0;
    final client = ApiClient(
      baseUrl: 'https://api.billket.com',
      client: MockClient((req) async {
        calls++;
        return http.Response('{"error":"Too many requests"}', 429, headers: {'retry-after': '45'});
      }),
    );
    expect(client.rateLimitedFor, isNull);
    final res = await client.get('/api/v1/sync/pull');
    expect(res.statusCode, 429);
    // Retry-After 45 s is longer than the 10 s the app will wait in place,
    // so it does not retry at all: one request only.
    expect(calls, 1);
    final left = client.rateLimitedFor;
    expect(left, isNotNull);
    expect(left!.inSeconds, inInclusiveRange(40, 45));
  });

  test('a busy server (503 + Retry-After) also starts the cool-down', () async {
    SharedPreferences.setMockInitialValues({});
    var calls = 0;
    final client = ApiClient(
      baseUrl: 'https://api.billket.com',
      client: MockClient((req) async {
        calls++;
        return http.Response('{"error":"Server busy"}', 503, headers: {'retry-after': '30'});
      }),
    );
    final res = await client.get('/api/v1/sync/pull');
    expect(res.statusCode, 503);
    expect(calls, 1);
    expect(client.rateLimitedFor, isNotNull);
  });

  test('Retry-After is read and capped', () {
    expect(ApiClient.retryAfterSeconds(http.Response('', 429, headers: {'retry-after': '7'})), 7);
    expect(ApiClient.retryAfterSeconds(http.Response('', 429, headers: {'retry-after': '99999'})), 300);
    expect(ApiClient.retryAfterSeconds(http.Response('', 429)), 30);
  });
}
