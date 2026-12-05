import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'elastech_frame_decoder.dart';
import 'capture_telemetry.dart';

class ElasTechBleNotification {
  const ElasTechBleNotification({
    required this.notificationIndex,
    required this.connectionSegment,
    required this.hostMonotonicNs,
    required this.hostUnixNs,
    required this.rawBytes,
    required this.frames,
  });

  final int notificationIndex;
  final int connectionSegment;
  final int hostMonotonicNs;
  final int hostUnixNs;
  final List<int> rawBytes;
  final List<List<int>> frames;

  int get framesInNotification => frames.length;
  bool get indexIsHardwareSequence => false;
  bool get sampleTimeKnown => false;
}

/// Shared Smart-H BLE input for live preview, diagnostics and formal capture.
class ElasTechBleDiagnosticController extends ChangeNotifier {
  ElasTechBleDiagnosticController({this.onEvent});
  static const methods =
      MethodChannel('edu.kit.teco.openWearable/elastech_ble_diagnostic');
  static const events =
      EventChannel('edu.kit.teco.openWearable/elastech_ble_diagnostic/events');
  static const notifyUuid = '0000ffe1-0000-1000-8000-00805f9b34fb';
  static const deviceName = 'Smart-H';

  final Map<String, Map<String, dynamic>> discovered = {};
  final List<Map<String, dynamic>> services = [];
  final telemetry = CaptureTelemetry();
  final void Function(Map<String, dynamic>)? onEvent;
  final _notificationStream =
      StreamController<ElasTechBleNotification>.broadcast(sync: true);
  StreamSubscription<dynamic>? _subscription;
  ElasTechFrameDecoder _decoder = ElasTechFrameDecoder();
  IOSink? _logSink;
  bool _disposed = false;
  bool supported = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool scanning = false;
  bool connecting = false;
  bool connected = false;
  bool notificationReady = false;
  bool recording = false;
  int connectionSegment = 0;
  int notificationsReceived = 0;
  int framesReceived = 0;
  int malformedNotifications = 0;
  String? selectedDevice;
  String? error;
  String? logPath;
  int? mtu;
  ElasTechBleNotification? lastNotification;

  Stream<ElasTechBleNotification> get notificationStream =>
      _notificationStream.stream;

  Future<void> _prepare() async {
    if (!supported) {
      throw UnsupportedError('ElasTech BLE diagnostics require Android.');
    }
    final granted =
        await [Permission.bluetoothScan, Permission.bluetoothConnect].request();
    if (granted.values.any((status) => !status.isGranted)) {
      throw StateError(
          'Allow Bluetooth scan and connection for the ElasTech belt.');
    }
    _subscription ??= events.receiveBroadcastStream().listen(
      (event) => acceptEvent(Map<String, dynamic>.from(event as Map)),
      onError: (Object failure) {
        error = failure.toString();
        _notify();
      },
    );
  }

  Future<void> scan() async {
    await _prepare();
    discovered.clear();
    error = null;
    scanning = true;
    _notify();
    try {
      await methods.invokeMethod<void>('scan');
    } catch (_) {
      scanning = false;
      _notify();
      rethrow;
    }
  }

  Future<void> stopScan() async {
    if (_subscription == null) return;
    connecting = false;
    await methods.invokeMethod<void>('stopScan');
  }

  Future<void> connectSmartH() async {
    await _prepare();
    if (connected || connecting) {
      throw StateError('Disconnect the current ElasTech device first.');
    }
    selectedDevice = null;
    discovered.clear();
    connecting = true;
    connected = false;
    notificationReady = false;
    error = null;
    _resetStreamState();
    _notify();
    try {
      await methods.invokeMethod<void>(
        'connectNamed',
        {'name': deviceName},
      );
    } catch (_) {
      connecting = false;
      _notify();
      rethrow;
    }
  }

  Future<void> connect(String address) async {
    await _prepare();
    if (connected || connecting) {
      throw StateError('Disconnect the current BLE diagnostic device first.');
    }
    selectedDevice = address;
    connecting = true;
    connected = false;
    notificationReady = false;
    error = null;
    _resetStreamState();
    _notify();
    try {
      await methods.invokeMethod<void>('connect', {'device': address});
    } catch (_) {
      connecting = false;
      _notify();
      rethrow;
    }
  }

  Future<void> disconnect() async {
    if (_subscription == null) return;
    connecting = false;
    await methods.invokeMethod<void>('disconnect');
  }

  void _resetStreamState() {
    _decoder = ElasTechFrameDecoder();
    services.clear();
    notificationsReceived = 0;
    framesReceived = 0;
    malformedNotifications = 0;
    lastNotification = null;
    notificationReady = false;
    mtu = null;
  }

  @visibleForTesting
  void acceptEvent(Map<String, dynamic> event) {
    if (_disposed) return;
    final segment = event['connection_segment'] as int? ?? 0;
    final stale = segment < connectionSegment;
    _writeLog({...event, if (stale) 'stale_connection_event': true});
    if (stale) return;
    if (event['event'] != 'found' && segment > connectionSegment) {
      connectionSegment = segment;
      _resetStreamState();
    }
    switch (event['event']) {
      case 'found':
        discovered[event['device'] as String] = Map.of(event);
      case 'scan_started':
        scanning = true;
      case 'scan_stopped':
        scanning = false;
      case 'connecting':
        connecting = true;
        connected = false;
        selectedDevice = event['device'] as String? ?? selectedDevice;
      case 'connection_state':
        final state = event['state'] as int?;
        if (state == 2) {
          connected = true;
          connecting = false;
          telemetry.reset(isDemo: false);
        }
      case 'mtu':
        mtu = event['mtu'] as int?;
      case 'services':
        services
          ..clear()
          ..addAll([
            for (final service in event['services'] as List? ?? [])
              Map<String, dynamic>.from(service as Map),
          ]);
      case 'notification_ready':
        notificationReady = event['ok'] == true;
        if (!notificationReady) {
          error = 'FFE1 notification subscription failed.';
        }
      case 'notification':
        _acceptNotification(event);
      case 'disconnected':
        connected = false;
        connecting = false;
        notificationReady = false;
        _decoder = ElasTechFrameDecoder();
        telemetry.finish(stopClock: false);
        _notificationStream.addError(
          StateError('ElasTech BLE device disconnected'),
        );
      case 'connect_failed':
        connected = false;
        connecting = false;
        notificationReady = false;
        error = event['message']?.toString() ?? 'ElasTech connection failed.';
      case 'error':
        error = event['message']?.toString() ?? 'BLE diagnostic error.';
        if (!connected) connecting = false;
    }
    onEvent?.call(event);
    _notify();
  }

  void _acceptNotification(Map<String, dynamic> event) {
    try {
      final bytes = _decodeHex(event['raw_hex'] as String? ?? '');
      final frames = _decoder.decode(bytes).toList(growable: false);
      final notification = ElasTechBleNotification(
        notificationIndex: event['notification_index'] as int,
        connectionSegment: event['connection_segment'] as int,
        hostMonotonicNs: event['host_monotonic_ns'] as int,
        hostUnixNs: event['host_unix_ns'] as int,
        rawBytes: bytes,
        frames: frames,
      );
      notificationsReceived++;
      framesReceived += frames.length;
      lastNotification = notification;
      final elapsedUs = telemetry.nowUs;
      for (final frame in frames) {
        telemetry.observe(
          'ElasTech BLE',
          'ELASTECH',
          [(frame[1] << 8) | frame[2]],
          elapsedUs: elapsedUs,
          rateFieldRaw: frame[3],
        );
      }
      _notificationStream.add(notification);
    } catch (failure) {
      malformedNotifications++;
      error = 'Malformed BLE notification: $failure';
    }
  }

  Future<void> startLog() async {
    if (recording) return;
    await _prepare();
    final root = await getApplicationDocumentsDirectory();
    final directory = Directory(p.join(root.path, 'elastech_ble_diagnostics'));
    await directory.create(recursive: true);
    final stamp = DateTime.now()
        .toUtc()
        .toIso8601String()
        .replaceAll(':', '')
        .replaceAll('.', '')
        .replaceAll('-', '');
    final file = File(p.join(directory.path, 'elastech_ble_$stamp.jsonl'));
    final sink = file.openWrite(mode: FileMode.writeOnly);
    _logSink = sink;
    recording = true;
    logPath = file.path;
    sink.writeln(
      jsonEncode({
        'record_type': 'header',
        'format_version': 1,
        'transport': 'ble',
        'source': 'elastech_ble_diagnostic',
        'service_uuid': '0000ffe0-0000-1000-8000-00805f9b34fb',
        'notify_uuid': notifyUuid,
        'sample_time_known': false,
        'hardware_sequence_present': false,
        'notification_index_is_hardware_sequence': false,
        'selected_device': selectedDevice,
        'connection_segment': connectionSegment,
        'services': services,
        'started_unix_us': DateTime.now().microsecondsSinceEpoch,
      }),
    );
    await sink.flush();
    _notify();
  }

  void _writeLog(Map<String, dynamic> event) {
    if (!recording) return;
    _logSink?.writeln(jsonEncode(event));
  }

  Future<void> stopLog() async {
    final sink = _logSink;
    if (sink == null) return;
    recording = false;
    _logSink = null;
    sink.writeln(
      jsonEncode({
        'record_type': 'footer',
        'host_unix_us': DateTime.now().microsecondsSinceEpoch,
        'connection_segment': connectionSegment,
        'notifications_received': notificationsReceived,
        'frames_received': framesReceived,
        'malformed_notifications': malformedNotifications,
        'sample_time_known': false,
        'hardware_sequence_present': false,
      }),
    );
    await sink.flush();
    await sink.close();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stopLog());
    unawaited(_subscription?.cancel());
    unawaited(_notificationStream.close());
    telemetry.dispose();
    super.dispose();
  }
}

List<int> _decodeHex(String hex) {
  if (hex.length.isOdd) throw const FormatException('Odd hexadecimal length');
  return [
    for (var index = 0; index < hex.length; index += 2)
      int.parse(hex.substring(index, index + 2), radix: 16),
  ];
}
