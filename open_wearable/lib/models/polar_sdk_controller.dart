import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'polar_heart_rate_stats.dart';
import 'polar_waveform_preview.dart';

/// Values carried by a single heart-rate notification, stamped on receipt.
class PolarHeartRateReading {
  const PolarHeartRateReading({
    required this.receivedAt,
    required this.connectionSegment,
    required this.bpm,
    required this.rrMs,
  });

  final Duration receivedAt;
  final int connectionSegment;
  final int? bpm;
  final List<int> rrMs;
}

/// Android adapter for the pinned official Polar SDK. Never synthesizes data.
class PolarSdkController extends ChangeNotifier {
  PolarSdkController({this.onEvent});
  static const methods = MethodChannel('edu.kit.teco.openWearable/polar_sdk');
  static const events =
      EventChannel('edu.kit.teco.openWearable/polar_sdk/events');
  final void Function(Map<String, dynamic>)? onEvent;
  final _lanPreviewEvents =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final Map<String, Map<String, dynamic>> discovered = {};
  StreamSubscription<dynamic>? _subscription;
  Timer? _connectTimeout;
  bool _disposed = false;
  bool connected = false;
  bool connecting = false;
  bool reconnecting = false;
  bool scanning = false;
  bool _autoConnect = false;
  bool _recordWaveforms = true;
  bool _recordingWaveforms = false;
  bool _previewWaveforms = false;
  bool _startupWaveforms = false;
  bool _lanPreviewWaveforms = false;
  bool? deviceTimeSet;
  Map<String, dynamic>? lastTimeSet;
  final Map<String, Map<String, dynamic>> streamSettings = {};
  final Map<String, Map<String, dynamic>> streamStates = {};
  final Map<String, String> streamWarnings = {};
  final Map<String, String> _streamErrors = {};
  int _streamRunId = 0;
  int connectionSegment = 0;
  String? deviceId;
  String? _connectionError;
  String? get error => _connectionError ?? _streamErrors.values.lastOrNull;
  set error(String? value) => _connectionError = value;
  bool get recordWaveforms => _recordWaveforms;
  @visibleForTesting
  bool get lanWaveformPreviewRequested => _lanPreviewWaveforms;
  set recordWaveforms(bool value) {
    if (_recordWaveforms == value) return;
    _recordWaveforms = value;
    if (!value) waveformPreview.clear();
    _notify();
    unawaited(setWaveformPreview(_previewWaveforms));
  }

  int? bpm;
  int? battery;
  List<int> rrMs = [];
  static const heartRateWindow = Duration(seconds: 60);
  final Stopwatch _receiptClock = Stopwatch()..start();
  final Queue<PolarHeartRateReading> _heartRateHistory = Queue();
  final PolarWaveformPreview waveformPreview = PolarWaveformPreview();
  Duration? _firstHeartRateAt;
  Duration? _previewEndedAt;
  bool? strapContact;

  /// Passive fan-out of events already accepted by the shared native adapter.
  /// Listeners must not interpret this as a second BLE subscription.
  Stream<Map<String, dynamic>> get lanPreviewEventStream =>
      _lanPreviewEvents.stream;

  Duration? get previewElapsed {
    final first = _firstHeartRateAt;
    return first == null ? null : (_previewEndedAt ?? receiptTime) - first;
  }

  Iterable<PolarHeartRateReading> get heartRateHistory =>
      _heartRateHistory.map((reading) => reading);
  Duration get receiptTime => _receiptClock.elapsed;
  Duration? get timeSinceHeartRate => _heartRateHistory.isEmpty
      ? null
      : receiptTime - _heartRateHistory.last.receivedAt;
  final Map<String, String> deviceInfo = {};
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> _prepare() async {
    if (!supported) {
      throw UnsupportedError('Polar SDK capture requires Android.');
    }
    final granted =
        await [Permission.bluetoothScan, Permission.bluetoothConnect].request();
    if (granted.values.any((status) => !status.isGranted)) {
      throw StateError('Allow Bluetooth scan and connection to use H10.');
    }
    _subscription ??= events.receiveBroadcastStream().listen(
      (event) => acceptEvent(Map<String, dynamic>.from(event as Map)),
      onError: (Object e) {
        error = e.toString();
        _notify();
      },
    );
  }

  Future<void> scan({bool autoConnect = false}) async {
    await _prepare();
    if (deviceId != null || connecting) {
      throw StateError('Disconnect the current H10 first.');
    }
    _autoConnect = autoConnect;
    discovered.clear();
    error = null;
    scanning = true;
    connecting = autoConnect;
    _notify();
    try {
      await methods.invokeMethod<void>('scan');
    } catch (_) {
      _autoConnect = false;
      scanning = false;
      connecting = false;
      _notify();
      rethrow;
    }
  }

  Future<void> connect(String id) async {
    await _prepare();
    if (deviceId != null) {
      throw StateError('Disconnect the current H10 first.');
    }
    _autoConnect = false;
    deviceId = id;
    connecting = true;
    reconnecting = false;
    deviceTimeSet = null;
    lastTimeSet = null;
    _resetStreamState();
    connectionSegment = 0;
    _clearHeartRatePreview();
    battery = null;
    deviceInfo.clear();
    error = null;
    _notify();
    try {
      await methods.invokeMethod<void>('connect', {'device': id});
      _connectTimeout?.cancel();
      _connectTimeout = Timer(const Duration(seconds: 20), () {
        if (!connecting) return;
        unawaited(disconnect().catchError((Object _) {}));
        error = 'Connection timed out. Wear the strap and try again.';
        _notify();
      });
    } catch (_) {
      connecting = false;
      deviceId = null;
      _notify();
      rethrow;
    }
  }

  /// Drops live readings when the operator changes participants.
  void resetHeartRatePreview() {
    _clearHeartRatePreview();
    _notify();
  }

  void _clearHeartRatePreview() {
    bpm = null;
    rrMs = [];
    _heartRateHistory.clear();
    _firstHeartRateAt = null;
    _previewEndedAt = null;
    strapContact = null;
    waveformPreview.clear();
  }

  Future<void> disconnect() async {
    _connectTimeout?.cancel();
    _autoConnect = false;
    scanning = false;
    if (deviceId == null) connecting = false;
    _notify();
    if (_subscription != null) {
      await methods.invokeMethod<void>('disconnect');
    }
  }

  Future<void> setRecording(bool active) async {
    _recordingWaveforms = active;
    if (active) {
      _resetStreamState();
      _notify();
    }
    await _syncWaveformStreams();
  }

  /// Live Data, LAN preview and formal recording share native ECG/ACC streams.
  /// The request stays on until all owners have released it.
  Future<void> setWaveformPreview(bool active) async {
    _previewWaveforms = active;
    try {
      await _syncWaveformStreams();
    } catch (caught) {
      error = 'Could not update the H10 waveform preview: $caught';
      _notify();
    }
  }

  Future<void> setLanWaveformPreview(bool active) async {
    _lanPreviewWaveforms = active;
    try {
      await _syncWaveformStreams();
    } catch (caught) {
      error = 'Could not update the H10 LAN waveform preview: $caught';
      _notify();
    }
  }

  /// Independent owner used by recording preflight. Releasing it cannot stop
  /// Live Data or a formal recording that still owns the same native streams.
  Future<void> setStartupWaveformPreview(bool active) async {
    _startupWaveforms = active;
    try {
      await _syncWaveformStreams();
    } catch (caught) {
      error = 'Could not prepare the H10 recording streams: $caught';
      _notify();
      rethrow;
    }
  }

  Future<void> _syncWaveformStreams() async {
    if (_subscription == null) return;
    final requested = _recordingWaveforms ||
        _previewWaveforms ||
        _startupWaveforms ||
        _lanPreviewWaveforms;
    // Also clear a stale native request while disconnected; otherwise the
    // native reconnect path could restart streams after both owners released.
    await methods.invokeMethod<void>('setRecording', {
      'streams': connected && requested && recordWaveforms,
    });
  }

  void _resetStreamState() {
    streamSettings.clear();
    streamStates.clear();
    streamWarnings.clear();
    _streamErrors.clear();
  }

  bool _isStaleStreamEvent(Map<String, dynamic> event) {
    final segment = event['connection_segment'] as int?;
    final run = event['stream_run_id'] as int?;
    if (segment != null && segment < connectionSegment) return true;
    if (run == null) return false;
    if (run < _streamRunId) return true;
    if (run > _streamRunId) {
      _streamRunId = run;
      _resetStreamState();
    }
    return false;
  }

  void _acceptStreamState(Map<String, dynamic> event) {
    final stream = event['stream'] as String;
    streamStates[stream] = Map.of(event);
    switch (event['state']) {
      case 'starting':
      case 'receiving':
        streamWarnings.remove(stream);
        _streamErrors.remove(stream);
      case 'delayed':
        streamWarnings[stream] =
            event['message']?.toString() ?? 'Waiting for $stream samples.';
      case 'failed':
        streamWarnings.remove(stream);
        _streamErrors[stream] =
            event['message']?.toString() ?? '$stream stream failed.';
      case 'stopped':
        streamWarnings.remove(stream);
    }
  }

  /// Shared event boundary for native data and fixture-driven unit tests.
  @visibleForTesting
  void acceptEvent(Map<String, dynamic> event) {
    if (_disposed) return;
    if (event['event'] != 'connected' && _isStaleStreamEvent(event)) {
      onEvent?.call({...event, 'stale_stream_event': true});
      return;
    }
    switch (event['event']) {
      case 'found':
        final id = event['device'] as String;
        discovered[id] = event;
        if (_autoConnect && event['connectable'] != false) {
          _autoConnect = false;
          unawaited(
            connect(id).catchError((Object caught) {
              error = caught is StateError ? caught.message : caught.toString();
              _notify();
            }),
          );
        }
      case 'scan_started':
        scanning = true;
      case 'scan_stopped':
        scanning = false;
        if (_autoConnect) {
          _autoConnect = false;
          connecting = false;
          error =
              'No connectable Polar H10 found. Wear the strap, keep it nearby, and try again.';
        }
      case 'connected':
        _autoConnect = false;
        connected = true;
        connecting = false;
        reconnecting = false;
        deviceId = event['device'] as String?;
        connectionSegment = event['connection_segment'] as int? ?? 0;
        deviceTimeSet = null;
        lastTimeSet = null;
        _streamRunId = 0;
        _resetStreamState();
        error = null;
        bpm = null;
        rrMs = [];
        strapContact = null;
        waveformPreview.clear();
        _previewEndedAt = null;
        _connectTimeout?.cancel();
        if (_recordingWaveforms || _previewWaveforms || _lanPreviewWaveforms) {
          unawaited(_syncWaveformStreams());
        }
      case 'connection_lost':
        _autoConnect = false;
        connected = false;
        connecting = false;
        reconnecting = true;
        streamWarnings.clear();
        _previewEndedAt = receiptTime;
        _connectTimeout?.cancel();
        error = 'H10 connection lost; reconnecting…';
      case 'disconnected':
        _autoConnect = false;
        connected = false;
        connecting = false;
        reconnecting = false;
        deviceId = null;
        streamWarnings.clear();
        _previewEndedAt ??= receiptTime;
        _connectTimeout?.cancel();
        if (error == 'H10 connection lost; reconnecting…') error = null;
      case 'time_set':
        deviceTimeSet = event['ok'] == true;
        lastTimeSet = Map.of(event);
      case 'stream_state':
        _acceptStreamState(event);
      case 'stream_settings':
        streamSettings[event['stream'] as String] = Map.of(event);
      case 'battery':
        battery = event['battery'] as int?;
      case 'device_info':
        deviceInfo[event['uuid'] as String] = event['value'] as String;
      case 'hr':
        final samples = event['samples'] as List? ?? [];
        if (samples.isNotEmpty) {
          final sample = samples.last as Map;
          bpm = sample['bpm'] as int?;
          strapContact = sample['contact_supported'] == true
              ? sample['contact'] as bool?
              : null;
          rrMs = List<int>.from(sample['rr_ms'] as List? ?? []);
          if (connected) {
            final now = receiptTime;
            final validBpm = PolarHeartRateStats.validBpm(sample);
            if (validBpm != null) _firstHeartRateAt ??= now;
            _heartRateHistory.add(
              PolarHeartRateReading(
                receivedAt: now,
                connectionSegment: connectionSegment,
                bpm: validBpm,
                rrMs: [
                  for (final value in samples)
                    ...List<int>.from((value as Map)['rr_ms'] as List? ?? []),
                ],
              ),
            );
            final cutoff = now - heartRateWindow;
            while (_heartRateHistory.length > 1 &&
                (_heartRateHistory.first.receivedAt < cutoff ||
                    _heartRateHistory.length > 240)) {
              _heartRateHistory.removeFirst();
            }
          }
        }
      case 'error':
        final stream = event['stream'] as String?;
        if (stream == null) {
          error = event['message']?.toString();
          if (_autoConnect) {
            _autoConnect = false;
            if (deviceId == null) connecting = false;
          }
        } else {
          _streamErrors[stream] =
              event['message']?.toString() ?? '$stream error.';
        }
    }
    waveformPreview.acceptEvent(
      event,
      fallbackConnectionSegment: connectionSegment,
      fallbackStreamRunId: _streamRunId,
    );
    if (!_lanPreviewEvents.isClosed &&
        const {'hr', 'ecg', 'acc'}.contains(event['event'])) {
      _lanPreviewEvents.add(Map<String, dynamic>.of(event));
    }
    onEvent?.call(event);
    // Waveform batches update the recorder without rebuilding H10 controls.
    if (!const {'ecg', 'acc'}.contains(event['event'])) _notify();
  }

  Map<String, Object?> get metadata => {
        'adapter': 'polar_official_sdk',
        'sdk_version': '8.3.0',
        'device_id': deviceId,
        'connected': connected,
        'device_info': Map.of(deviceInfo),
        'requested_streams': [
          'HR',
          'RR',
          if (recordWaveforms) ...['ECG', 'ACC'],
        ],
        'device_time_set': deviceTimeSet,
        'time_set': lastTimeSet,
        'stream_settings': Map.of(streamSettings),
        'stream_states': Map.of(streamStates),
        'active_stream_warnings': Map.of(streamWarnings),
        'stream_run_id': _streamRunId,
        'clock_accuracy_verified': false,
        'clock_accuracy_ns': null,
        'connection_segment': connectionSegment,
        'hardware_validated': false,
      };
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _connectTimeout?.cancel();
    unawaited(_subscription?.cancel());
    unawaited(_lanPreviewEvents.close());
    super.dispose();
  }
}
