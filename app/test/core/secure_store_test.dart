import 'package:billket/core/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sign-in, PIN, role and plan move out of plain preferences on first start', () async {
    SharedPreferences.setMockInitialValues({
      'session.token': 'jwt-abc',
      'session.pin': '12345',
      'session.roleCode': 'owner',
      'subscription.tier': 'gold',
      'session.mobile': '9876543210', // not sensitive: stays where it is
    });
    SecureStore.resetForTesting();
    final prefs = await SharedPreferences.getInstance();
    await SecureStore.instance.load(prefs);

    expect(SecureStore.instance.read('session.token'), 'jwt-abc');
    expect(SecureStore.instance.read('session.pin'), '12345');
    expect(SecureStore.instance.read('subscription.tier'), 'gold');
    expect(prefs.getString('session.token'), isNull);
    expect(prefs.getString('session.pin'), isNull);
    expect(prefs.getString('session.roleCode'), isNull);
    expect(prefs.getString('session.mobile'), '9876543210');
  });

  test('a value already in encrypted storage is never replaced by an old plain copy', () async {
    SharedPreferences.setMockInitialValues({'session.token': 'old-plain'});
    SecureStore.resetForTesting({'session.token': 'current'});
    final prefs = await SharedPreferences.getInstance();
    await SecureStore.instance.load(prefs);
    expect(SecureStore.instance.read('session.token'), 'current');
    expect(prefs.getString('session.token'), isNull);
  });

  test('write, delete and sign-out clearing', () async {
    SharedPreferences.setMockInitialValues({});
    SecureStore.resetForTesting();
    await SecureStore.instance.load();
    await SecureStore.instance.write('plan.1', '{"tier":"silver"}');
    expect(SecureStore.instance.read('plan.1'), contains('silver'));
    await SecureStore.instance.delete('plan.1');
    expect(SecureStore.instance.read('plan.1'), isNull);
    await SecureStore.instance.write('session.token', 't');
    await SecureStore.instance.deleteAll();
    expect(SecureStore.instance.read('session.token'), isNull);
  });
}
