import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:billket/core/api_client.dart';
import 'package:billket/core/legal_links.dart';

/// A server that answers /health and records the delete request it receives.
MockClient server(http.Response Function(http.Request req) onDelete, List<http.Request> seen) {
  return MockClient((req) async {
    if (req.url.path == '/health') return http.Response('ok', 200);
    seen.add(req);
    return onDelete(req);
  });
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'api.base_url': 'https://api.test'}));

  test('delete sends DELETE with the typed confirmation and the proof, and returns the count', () async {
    final seen = <http.Request>[];
    final client = ApiClient(client: server((_) => http.Response(jsonEncode({'success': true, 'businessesDeleted': 2}), 200), seen));
    client.setToken('owner-token');
    final deleted = await client.deleteAccount(otp: '482913', sessionId: 'otp-1');
    expect(deleted, 2);
    final req = seen.single;
    expect(req.method, 'DELETE');
    expect(req.url.path, '/api/v1/auth/account');
    expect(req.headers['Authorization'], 'Bearer owner-token');
    expect(jsonDecode(req.body), {'confirm': 'DELETE', 'otp': '482913', 'sessionId': 'otp-1'});
  });

  test('"confirm it is you" comes back as a typed error the screen can act on', () async {
    final client = ApiClient(client: server(
      (_) => http.Response(jsonEncode({'error': 'Confirm it is you', 'code': 'REAUTH_REQUIRED', 'signInMethod': 'phone'}), 401),
      [],
    ));
    client.setToken('old-token');
    await expectLater(
      client.deleteAccount(),
      throwsA(isA<AccountDeletionException>()
          .having((e) => e.needsConfirmation, 'needsConfirmation', true)
          .having((e) => e.signInMethod, 'signInMethod', 'phone')),
    );
  });

  test('a server failure is an error, never a silent success', () async {
    final client = ApiClient(client: server((_) => http.Response('oops', 500), []));
    client.setToken('owner-token');
    await expectLater(
      client.deleteAccount(),
      throwsA(isA<AccountDeletionException>().having((e) => e.needsConfirmation, 'needsConfirmation', false)),
    );
  });

  test('legal pages point at the permanent billket.com addresses', () {
    expect(LegalLinks.privacy.toString(), 'https://billket.com/privacy');
    expect(LegalLinks.terms.toString(), 'https://billket.com/terms');
    expect(LegalLinks.accountDeletion.toString(), 'https://billket.com/account-deletion');
  });
}
