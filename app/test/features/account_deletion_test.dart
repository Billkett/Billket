import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:billket/core/api_client.dart';
import 'package:billket/core/session.dart';
import 'package:billket/core/subscription_service.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/core/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A server whose account-deletion endpoint answers with [status].
ApiClient serverAnswering(int status, Map<String, dynamic> body) => ApiClient(
      client: MockClient((req) async {
        if (req.url.path == '/health') return http.Response('ok', 200);
        return http.Response(jsonEncode(body), status);
      }),
    );

Future<(Session, int)> sessionWithBusiness() async {
  final session = Session();
  final repo = Repository.instance;
  final bizId = await repo.createBusiness(Business(name: 'Business To Be Deleted', phone: '9988776655', subscriptionTier: 'free'));
  await session.completeOnboarding(bizId);
  await repo.upsertCustomer(Customer(name: 'Customer Delete Target', phone: '9988776655'), businessIdOverride: bizId);
  return (session, bizId);
}

void main() {
  final realClient = ApiClient.instance;
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'api.base_url': 'https://api.test'});
  });
  tearDown(() => ApiClient.instance = realClient);

  test('when the server confirms, the phone is wiped and the session reset', () async {
    ApiClient.instance = serverAnswering(200, {'success': true, 'businessesDeleted': 1});
    final (session, _) = await sessionWithBusiness();
    await session.updateToken('owner-token');

    final deleted = await session.deleteEntireAccount();

    expect(deleted, 1);
    expect(await Repository.instance.allBusinesses(), isEmpty);
    expect(session.businessId, isNull);
    expect(session.mobile, isNull);
    expect(session.onboarded, false);
    expect(SubscriptionService.instance.currentTier, SubscriptionTier.free);
  });

  test('when the server refuses, nothing on the phone is wiped', () async {
    ApiClient.instance = serverAnswering(500, {'error': 'Nothing was deleted because of a server problem.', 'code': 'DELETION_FAILED'});
    final (session, bizId) = await sessionWithBusiness();
    await session.updateToken('owner-token');

    await expectLater(session.deleteEntireAccount(), throwsA(isA<AccountDeletionException>()));

    expect((await Repository.instance.allBusinesses()).map((b) => b.id), contains(bizId));
    expect(session.businessId, bizId);
  });

  test('without a server session nothing is deleted anywhere', () async {
    final (session, bizId) = await sessionWithBusiness();
    await expectLater(session.deleteEntireAccount(), throwsA(isA<AccountDeletionException>()));
    expect((await Repository.instance.allBusinesses()).map((b) => b.id), contains(bizId));
  });
}
