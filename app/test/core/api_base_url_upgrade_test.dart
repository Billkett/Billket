import 'package:flutter_test/flutter_test.dart';
import 'package:billket/core/api_client.dart';

void main() {
  group('Saved server address upgrade to HTTPS', () {
    test('old built-in HTTP address moves to the new HTTPS default', () {
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49', 'https://api.example.in'),
        'https://api.example.in',
      );
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49/', 'https://api.example.in/'),
        'https://api.example.in',
      );
    });

    test('nothing changes while the build default is still HTTP', () {
      expect(
        ApiClient.upgradeSavedBaseUrl('http://43.204.237.49', 'http://43.204.237.49'),
        'http://43.204.237.49',
      );
    });

    test('an address the user typed is never overridden', () {
      expect(
        ApiClient.upgradeSavedBaseUrl('http://192.168.1.50:4000', 'https://api.example.in'),
        'http://192.168.1.50:4000',
      );
      expect(
        ApiClient.upgradeSavedBaseUrl('https://my-own-server.in', 'https://api.example.in'),
        'https://my-own-server.in',
      );
    });
  });
}
