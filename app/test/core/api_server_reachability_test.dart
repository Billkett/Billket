import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:billket/core/api_client.dart';

/// A fake network: [up] lists the server addresses that answer /health.
MockClient network(Set<String> up, {List<String>? calls, int failFirst = 0}) {
  var failures = 0;
  return MockClient((req) async {
    final base = '${req.url.scheme}://${req.url.authority}';
    calls?.add(base);
    if (failures < failFirst) {
      failures++;
      throw http.ClientException('network blip');
    }
    return up.contains(base) ? http.Response('ok', 200) : http.Response('down', 503);
  });
}

void main() {
  final builtIn = ApiClient.defaultBaseUrl;

  test('a wrong saved address moves back to the built-in server by itself', () async {
    SharedPreferences.setMockInitialValues({'api.base_url': 'http://10.9.9.9:4000'});
    final client = ApiClient(client: network({builtIn}));
    await client.ensureReady();
    expect(client.baseUrl, 'http://10.9.9.9:4000');

    expect(await client.ping(), isTrue);
    expect(client.baseUrl, builtIn);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('api.base_url'), builtIn, reason: 'saved, so the next start uses it too');
  });

  test('a working address the user chose is kept', () async {
    SharedPreferences.setMockInitialValues({'api.base_url': 'https://my-own-server.in'});
    final client = ApiClient(client: network({'https://my-own-server.in', builtIn}));
    expect(await client.ping(), isTrue);
    expect(client.baseUrl, 'https://my-own-server.in');
  });

  test('one dropped request does not count as offline', () async {
    SharedPreferences.setMockInitialValues({});
    final client = ApiClient(client: network({builtIn}, failFirst: 1));
    expect(await client.ping(), isTrue);
  });

  test('server restarting: offline, and the address is left alone', () async {
    SharedPreferences.setMockInitialValues({});
    final client = ApiClient(client: network({}));
    expect(await client.ping(), isFalse);
    expect(client.baseUrl, builtIn);
  });
}
