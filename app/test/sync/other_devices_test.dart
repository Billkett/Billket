import 'package:billket/sync/other_devices_banner.dart';
import 'package:billket/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Other phones that may hold offline bills', () {
    test('reads the server report', () {
      final d = OtherDevice.fromJson({
        'deviceId': 'phone-b',
        'deviceName': 'Android phone (bill series B)',
        'state': 'waiting',
        'pendingCount': 3,
        'lastSeenAt': '2026-12-08T04:50:00.000Z',
        'oldestPendingAt': '2026-12-08T04:40:00.000Z',
      });
      expect(d.name, 'Android phone (bill series B)');
      expect(d.state, 'waiting');
      expect(d.pendingCount, 3);
      expect(d.lastSeenAt, isNotNull);
    });

    test('a phone without a name is "Another phone"', () {
      final d = OtherDevice.fromJson({'deviceId': 'x', 'deviceName': '  ', 'state': 'offline'});
      expect(d.name, 'Another phone');
      expect(d.pendingCount, 0);
    });

    test('describes each device for the devices list', () {
      final waiting = OtherDevice.fromJson({'deviceId': 'a', 'state': 'waiting', 'pendingCount': 1});
      expect(describeOtherDevice(waiting), 'Saving 1 change to the cloud.');
      final idle = OtherDevice.fromJson({'deviceId': 'b', 'deviceName': 'iPhone', 'state': 'offline'});
      expect(describeOtherDevice(idle, showName: true), 'iPhone: Last used a while ago.');
      final refused = OtherDevice.fromJson({'deviceId': 'c', 'state': 'error', 'failedCount': 2, 'lastError': 'Product not found'});
      expect(describeOtherDevice(refused), startsWith('2 changes were refused by the server: Product not found.'));
    });

    test('times read naturally', () {
      final now = DateTime(2026, 12, 8, 11, 30);
      expect(whenText(DateTime(2026, 12, 8, 10, 20), now: now), '10:20 AM today');
      expect(whenText(DateTime(2026, 12, 7, 18, 5), now: now), 'yesterday 6:05 PM');
      expect(whenText(DateTime(2026, 12, 3, 18, 5), now: now), '3 Dec, 6:05 PM');
    });
  });
}
