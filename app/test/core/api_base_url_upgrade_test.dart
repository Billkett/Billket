import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:billket/core/api_client.dart';
import 'package:billket/core/session.dart';

void main() {
  group('Saved server address upgrade', () {
    test('this build points at the secure server', () {
      expect(ApiClient.defaultBaseUrl, 'https://api.billket.com');
    });

    test('the old unencrypted address moves to HTTPS', () {
      for (final old in ['http://13.234.99.66', 'http://13.234.99.66/', 'http://13.234.99.66:4000']) {
        expect(ApiClient.upgradeSavedBaseUrl(old, ApiClient.defaultBaseUrl), 'https://api.billket.com');
      }
    });

    test('old 43.204.237.49 address moves to the new default', () {
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49', 'https://api.billket.com'),
        'https://api.billket.com',
      );
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49:4000/', 'https://api.billket.com'),
        'https://api.billket.com',
      );
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49', 'https://api.example.in/'),
        'https://api.example.in',
      );
    });

    test('never moves to another legacy address', () {
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49', 'http://43.204.237.49:4000'),
        'http://43.204.237.49',
      );
    });

    test('an address the user typed is never overridden', () {
      expect(
        ApiClient.upgradeSavedBaseUrl('http://192.168.1.50:4000', 'http://13.234.99.66'),
        'http://192.168.1.50:4000',
      );
      expect(
        ApiClient.upgradeSavedBaseUrl('https://my-own-server.in', 'http://13.234.99.66'),
        'https://my-own-server.in',
      );
    });

    test('phone on the old unencrypted address moves to HTTPS on load', () async {
      SharedPreferences.setMockInitialValues({'api.base_url': 'http://13.234.99.66'});
      final client = ApiClient();
      await client.ensureReady();
      expect(client.baseUrl, 'https://api.billket.com');
    });

    test('saved old address is rewritten on load', () async {
      SharedPreferences.setMockInitialValues({'api.base_url': 'http://43.204.237.49'});
      final client = ApiClient();
      await client.ensureReady();
      expect(client.baseUrl, 'https://api.billket.com');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('api.base_url'), 'https://api.billket.com');
    });
  });

  group('Rejected login', () {
    test('server rejecting the saved login signs out so the login screen shows', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({
        'session.businessId': 1,
        'session.mobile': '9876543210',
        'session.token': 'token-signed-with-old-secret',
        'session.onboarded': true,
      });
      final session = Session();
      await session.load();
      expect(session.businessId, 1);

      ApiClient.onAuthExpired?.call();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(session.token, isNull);
      expect(session.businessId, isNull); // AppGate shows the login flow
    });
  });
}
