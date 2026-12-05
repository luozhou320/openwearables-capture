import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

class LanPreviewAssets {
  const LanPreviewAssets({
    required this.index,
    required this.css,
    required this.javascript,
  });

  final String index;
  final String css;
  final String javascript;

  static Future<LanPreviewAssets> load() async => LanPreviewAssets(
        index: await rootBundle.loadString('assets/lan_preview/index.html'),
        css: await rootBundle.loadString('assets/lan_preview/dashboard.css'),
        javascript:
            await rootBundle.loadString('assets/lan_preview/dashboard.js'),
      );
}

/// A latest-only application queue for one preview client.
///
/// A slow writer never grows a message backlog. After [sendTimeout], the client
/// is closed instead of allowing preview traffic to accumulate indefinitely.
class BoundedLatestSender {
  BoundedLatestSender({
    required Future<void> Function(String message) write,
    required Future<void> Function() close,
    this.sendTimeout = const Duration(milliseconds: 750),
  })  : _write = write,
        _close = close;

  final Future<void> Function(String message) _write;
  final Future<void> Function() _close;
  final Duration sendTimeout;
  String? _pending;
  bool _sending = false;
  bool _closed = false;

  bool get isClosed => _closed;
  bool get hasPendingMessage => _pending != null;

  void enqueue(String message) {
    if (_closed) return;
    _pending = message;
    if (!_sending) unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_sending || _closed) return;
    _sending = true;
    try {
      while (!_closed && _pending != null) {
        final message = _pending!;
        _pending = null;
        await _write(message).timeout(sendTimeout);
      }
    } catch (_) {
      await close();
    } finally {
      _sending = false;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pending = null;
    await _close();
  }
}

/// Token-protected, read-only HTTP/WebSocket server for local preview.
///
/// This is deliberately separate from the controllable WebSocket IPC endpoint.
/// Incoming WebSocket data is rejected and no device commands are accepted.
class LanPreviewServer {
  LanPreviewServer({
    required String token,
    required LanPreviewAssets assets,
    this.snapshotInterval = const Duration(milliseconds: 100),
    this.maxClients = 4,
    this.maxMessageBytes = 512 * 1024,
  })  : _token = token,
        _assets = assets;

  static const defaultPort = 8766;

  final String _token;
  final LanPreviewAssets _assets;
  final Duration snapshotInterval;
  final int maxClients;
  final int maxMessageBytes;
  final Set<WebSocket> _sockets = {};
  final Map<WebSocket, BoundedLatestSender> _senders = {};
  HttpServer? _server;
  Timer? _timer;
  Map<String, Object?> Function()? _snapshotSupplier;
  void Function(int clientCount)? onClientCountChanged;
  int _sequence = 0;

  bool get isRunning => _server != null;
  int get clientCount => _sockets.length;
  int get port => _server?.port ?? defaultPort;

  set snapshotSupplier(Map<String, Object?> Function()? supplier) {
    _snapshotSupplier = supplier;
  }

  Future<void> start({int port = defaultPort}) async {
    await stop();
    final server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      port,
      shared: true,
    );
    _server = server;
    server.listen(
      (request) => unawaited(_handleRequest(request)),
      onError: (_) {},
    );
    _timer = Timer.periodic(snapshotInterval, (_) => _broadcastSnapshot());
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        await _respond(request, HttpStatus.methodNotAllowed, 'Read only.');
        return;
      }
      if (!_authorized(request)) {
        request.response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Bearer realm="OpenWearables LAN preview"',
        );
        await _respond(
          request,
          HttpStatus.unauthorized,
          'Access token required.',
        );
        return;
      }
      final path = request.uri.path;
      if (path == '/ws') {
        if (!WebSocketTransformer.isUpgradeRequest(request)) {
          await _respond(request, HttpStatus.badRequest, 'WebSocket required.');
          return;
        }
        if (_sockets.length >= maxClients) {
          await _respond(
            request,
            HttpStatus.serviceUnavailable,
            'Preview full.',
          );
          return;
        }
        final socket = await WebSocketTransformer.upgrade(request);
        socket.pingInterval = const Duration(seconds: 5);
        _addClient(socket);
        return;
      }
      if (request.method == 'HEAD') {
        request.response.statusCode = switch (path) {
          '/' || '/dashboard.css' || '/dashboard.js' => HttpStatus.ok,
          _ => HttpStatus.notFound,
        };
        await request.response.close();
        return;
      }
      switch (path) {
        case '/':
          final assetQuery = '?token=${Uri.encodeQueryComponent(_token)}';
          await _respond(
            request,
            HttpStatus.ok,
            _assets.index.replaceAll('__ASSET_QUERY__', assetQuery),
            contentType: ContentType.html,
          );
        case '/dashboard.css':
          await _respond(
            request,
            HttpStatus.ok,
            _assets.css,
            contentType: ContentType('text', 'css', charset: 'utf-8'),
          );
        case '/dashboard.js':
          await _respond(
            request,
            HttpStatus.ok,
            _assets.javascript,
            contentType:
                ContentType('application', 'javascript', charset: 'utf-8'),
          );
        default:
          await _respond(request, HttpStatus.notFound, 'Not found.');
      }
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  bool _authorized(HttpRequest request) {
    final queryToken = request.uri.queryParameters['token'];
    final authorization =
        request.headers.value(HttpHeaders.authorizationHeader);
    final bearer = authorization?.startsWith('Bearer ') == true
        ? authorization!.substring(7)
        : null;
    final supplied = queryToken ?? bearer;
    return supplied != null && _constantTimeEquals(supplied, _token);
  }

  static bool _constantTimeEquals(String a, String b) {
    var difference = a.length ^ b.length;
    final length = a.length > b.length ? a.length : b.length;
    for (var index = 0; index < length; index++) {
      final left = index < a.length ? a.codeUnitAt(index) : 0;
      final right = index < b.length ? b.codeUnitAt(index) : 0;
      difference |= left ^ right;
    }
    return difference == 0;
  }

  static Future<void> _respond(
    HttpRequest request,
    int status,
    String body, {
    ContentType? contentType,
  }) async {
    final response = request.response;
    response.statusCode = status;
    response.headers.contentType = contentType ?? ContentType.text;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
          "connect-src 'self' ws:; img-src 'self' data:; base-uri 'none'; "
          "frame-ancestors 'none'",
    );
    response.write(body);
    await response.close();
  }

  void _addClient(WebSocket socket) {
    _sockets.add(socket);
    late final BoundedLatestSender sender;
    sender = BoundedLatestSender(
      write: (message) async {
        socket.add(message);
      },
      close: () async {
        _removeClient(socket);
        await socket.close(1001, 'Preview client disconnected');
      },
    );
    _senders[socket] = sender;
    socket.listen(
      (_) => unawaited(socket.close(1003, 'Read-only preview')),
      onError: (_) => unawaited(sender.close()),
      onDone: () => _removeClient(socket),
      cancelOnError: true,
    );
    onClientCountChanged?.call(clientCount);
  }

  void _removeClient(WebSocket socket) {
    if (_sockets.remove(socket)) {
      _senders.remove(socket);
      onClientCountChanged?.call(clientCount);
    }
  }

  void _broadcastSnapshot() {
    if (_sockets.isEmpty) return;
    final supplier = _snapshotSupplier;
    if (supplier == null) return;
    try {
      final snapshot = supplier();
      final message = jsonEncode({
        ...snapshot,
        'type': 'preview',
        'schema_version': 1,
        'sequence': ++_sequence,
      });
      if (utf8.encode(message).length > maxMessageBytes) {
        for (final sender in _senders.values.toList()) {
          unawaited(sender.close());
        }
        return;
      }
      for (final sender in _senders.values.toList()) {
        sender.enqueue(message);
      }
    } catch (_) {
      // Preview serialization must never propagate into acquisition state.
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    final server = _server;
    _server = null;
    final senders = _senders.values.toList();
    _senders.clear();
    _sockets.clear();
    if (senders.isNotEmpty) onClientCountChanged?.call(0);
    for (final sender in senders) {
      unawaited(sender.close());
    }
    if (server != null) await server.close(force: true);
  }
}
