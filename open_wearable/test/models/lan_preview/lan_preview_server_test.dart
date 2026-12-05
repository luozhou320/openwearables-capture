import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_server.dart';

void main() {
  const token = 'test-token-with-at-least-32-characters';
  const assets = LanPreviewAssets(
    index: '<html><script src="/dashboard.js__ASSET_QUERY__"></script></html>',
    css: 'body { color: black; }',
    javascript: 'const preview = true;',
  );

  group('BoundedLatestSender', () {
    test('keeps only the newest message while a write is in flight', () async {
      final blocker = Completer<void>();
      final writes = <String>[];
      var closeCount = 0;
      final sender = BoundedLatestSender(
        write: (message) {
          writes.add(message);
          return message == 'first' ? blocker.future : Future<void>.value();
        },
        close: () async => closeCount++,
      );

      sender.enqueue('first');
      sender.enqueue('second');
      sender.enqueue('third');
      expect(writes, ['first']);
      expect(sender.hasPendingMessage, isTrue);
      blocker.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(writes, ['first', 'third']);
      expect(sender.hasPendingMessage, isFalse);
      expect(closeCount, 0);
      await sender.close();
      sender.enqueue('ignored');
      expect(writes, ['first', 'third']);
      expect(closeCount, 1);
    });

    test('a timed-out write closes the client and drops its queue', () async {
      final never = Completer<void>();
      final closed = Completer<void>();
      final sender = BoundedLatestSender(
        write: (_) => never.future,
        close: () async => closed.complete(),
        sendTimeout: const Duration(milliseconds: 20),
      );
      sender.enqueue('first');
      sender.enqueue('newer');
      await closed.future.timeout(const Duration(seconds: 1));
      expect(sender.isClosed, isTrue);
      expect(sender.hasPendingMessage, isFalse);
    });
  });

  group('LanPreviewServer', () {
    late LanPreviewServer server;
    late HttpClient http;

    setUp(() async {
      server = LanPreviewServer(
        token: token,
        assets: assets,
        snapshotInterval: const Duration(milliseconds: 20),
      );
      server.snapshotSupplier = () => {
            'recording': false,
            'sent_host_unix_ns': '1700000000000000000',
          };
      await server.start(port: 0);
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await server.stop();
    });

    Uri uri(String path, {String? accessToken = token}) => Uri(
          scheme: 'http',
          host: InternetAddress.loopbackIPv4.address,
          port: server.port,
          path: path,
          queryParameters: accessToken == null ? null : {'token': accessToken},
        );

    Future<HttpClientResponse> request(
      String method,
      String path, {
      String? accessToken = token,
    }) async {
      final req =
          await http.openUrl(method, uri(path, accessToken: accessToken));
      return req.close();
    }

    test('HTTP requires the token, serves only GET/HEAD and sets headers',
        () async {
      var response = await request('GET', '/', accessToken: null);
      expect(response.statusCode, HttpStatus.unauthorized);
      await response.drain<void>();
      response = await request('GET', '/', accessToken: 'wrong');
      expect(response.statusCode, HttpStatus.unauthorized);
      await response.drain<void>();

      response = await request('GET', '/');
      expect(response.statusCode, HttpStatus.ok);
      expect(
        response.headers.value(HttpHeaders.cacheControlHeader),
        'no-store',
      );
      expect(response.headers.value('X-Content-Type-Options'), 'nosniff');
      expect(response.headers.value('Referrer-Policy'), 'no-referrer');
      expect(
        response.headers.value('Content-Security-Policy'),
        contains("script-src 'self'"),
      );
      final body = await response.transform(utf8.decoder).join();
      expect(body, contains('token=$token'));

      response = await request('HEAD', '/dashboard.css');
      expect(response.statusCode, HttpStatus.ok);
      expect(
        await response.fold<int>(0, (sum, chunk) => sum + chunk.length),
        0,
      );
      response = await request('GET', '/dashboard.js');
      expect(response.statusCode, HttpStatus.ok);
      expect(
        await response.transform(utf8.decoder).join(),
        'const preview = true;',
      );
      response = await request('POST', '/');
      expect(response.statusCode, HttpStatus.methodNotAllowed);
      await response.drain<void>();
      response = await request('GET', '/not-found');
      expect(response.statusCode, HttpStatus.notFound);
      await response.drain<void>();
    });

    test('WebSocket rejects a bad token and sends exact snapshot values',
        () async {
      await expectLater(
        WebSocket.connect(
          uri('/ws', accessToken: 'wrong').replace(scheme: 'ws').toString(),
        ),
        throwsA(isA<WebSocketException>()),
      );
      final socket =
          await WebSocket.connect(uri('/ws').replace(scheme: 'ws').toString());
      final raw =
          await socket.first.timeout(const Duration(seconds: 1)) as String;
      final snapshot = jsonDecode(raw) as Map<String, dynamic>;
      expect(snapshot['type'], 'preview');
      expect(snapshot['schema_version'], 1);
      expect(snapshot['sent_host_unix_ns'], '1700000000000000000');
      expect(snapshot['recording'], isFalse);
      await server.stop();
    });

    test('incoming WebSocket commands are closed as unsupported data',
        () async {
      final socket =
          await WebSocket.connect(uri('/ws').replace(scheme: 'ws').toString());
      final closed = Completer<void>();
      final subscription = socket.listen((_) {}, onDone: closed.complete);
      addTearDown(subscription.cancel);
      socket.add(jsonEncode({'command': 'start_recording'}));
      await closed.future.timeout(const Duration(seconds: 1));
      expect(socket.closeCode, 1003);
      expect(socket.closeReason, 'Read-only preview');
      final deadline = DateTime.now().add(const Duration(seconds: 1));
      while (server.clientCount != 0 && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(server.clientCount, 0);
    });

    test('client limit and stop release all connected browsers', () async {
      final smallServer = LanPreviewServer(
        token: token,
        assets: assets,
        maxClients: 1,
        snapshotInterval: const Duration(seconds: 1),
      )..snapshotSupplier = () => {'recording': false};
      await smallServer.start(port: 0);
      addTearDown(smallServer.stop);
      final smallUri = Uri(
        scheme: 'ws',
        host: InternetAddress.loopbackIPv4.address,
        port: smallServer.port,
        path: '/ws',
        queryParameters: {'token': token},
      );
      final socket = await WebSocket.connect(smallUri.toString());
      await expectLater(
        WebSocket.connect(smallUri.toString()),
        throwsA(isA<WebSocketException>()),
      );
      expect(smallServer.clientCount, 1);
      final closed = Completer<void>();
      final subscription = socket.listen((_) {}, onDone: closed.complete);
      addTearDown(subscription.cancel);
      await smallServer.stop();
      await closed.future.timeout(const Duration(seconds: 1));
      expect(smallServer.clientCount, 0);
    });
  });
}
