import 'dart:async';
import 'dart:convert';

import 'package:billket/sync/live_updates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('Reading the live stream', () {
    test('messages split across chunks, pings and several in one chunk', () {
      final p = SseParser();
      expect(p.add('retry: 5000\nevent: ready\ndata: {"at":"x"'), isEmpty);
      final first = p.add('}\n\n: ping\n\nevent: changes\ndata: {"source":"a"}\n\nevent: changes\ndata: {"source":null}\n\n');
      expect(first.map((m) => m.event).toList(), ['ready', 'changes', 'changes']);
      expect(first[1].data['source'], 'a');
      expect(p.add('event: changes\r\ndata: not-json\r\n\r\n'), isEmpty);
    });
  });

  group('Live connection', () {
    test('another device\'s change starts a sync; this phone\'s own change does not', () async {
      final controller = StreamController<List<int>>();
      var changes = 0;
      late http.BaseRequest seen;
      final live = LiveUpdates(
        clientId: 'app-me-1234567890',
        onChanges: () => changes++,
        clientFactory: () => MockClient.streaming((req, _) async {
          seen = req;
          return http.StreamedResponse(controller.stream, 200, headers: {'content-type': 'text/event-stream'});
        }),
      );
      live.ensure(baseUrl: 'https://api.example', token: 'tok', businessId: 'biz-1');
      await Future<void>.delayed(Duration.zero);
      controller.add(utf8.encode('event: ready\ndata: {"at":"now"}\n\n'));
      controller.add(utf8.encode('event: changes\ndata: {"type":"changes","source":"app-me-1234567890"}\n\n'));
      controller.add(utf8.encode('event: changes\ndata: {"type":"changes","source":"web-tab-1"}\n\n'));
      controller.add(utf8.encode('event: changes\ndata: {"type":"changes","source":null}\n\n'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(live.connected, isTrue);
      expect(changes, 2);
      expect(seen.url.toString(), 'https://api.example/api/v1/sync/live');
      expect(seen.headers['Authorization'], 'Bearer tok');
      expect(seen.headers['X-Business-Id'], 'biz-1');
      expect(seen.headers['X-Live-Client'], 'app-me-1234567890');

      live.stop();
      expect(live.connected, isFalse);
      await controller.close();
    });

    test('the same sign-in and business keep one connection', () async {
      var opened = 0;
      final live = LiveUpdates(
        clientId: 'app-me-1234567890',
        onChanges: () {},
        clientFactory: () => MockClient.streaming((req, _) async {
          opened++;
          return http.StreamedResponse(const Stream<List<int>>.empty(), 200);
        }),
      );
      live.ensure(baseUrl: 'https://a', token: 't', businessId: 'b');
      live.ensure(baseUrl: 'https://a', token: 't', businessId: 'b');
      await Future<void>.delayed(Duration.zero);
      expect(opened, 1);
      live.stop();
    });
  });
}
