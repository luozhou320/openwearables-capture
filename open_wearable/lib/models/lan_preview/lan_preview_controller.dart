import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/network/device_ip_address.dart';
import 'package:open_wearable/models/polar_sdk_controller.dart';
import 'package:open_wearable/models/sensor_streams.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lan_preview_buffer.dart';
import 'lan_preview_server.dart';
import 'lan_preview_state.dart';

class LanPreviewController extends ChangeNotifier {
  LanPreviewController({
    bool autoInitialize = true,
    int port = LanPreviewServer.defaultPort,
  }) : _port = port {
    if (autoInitialize) unawaited(initialize());
  }

  static const _enabledKey = 'lan_preview_enabled';
  static const _tokenKey = 'lan_preview_access_token';
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final int _port;
  final LanPreviewBuffer _buffer = LanPreviewBuffer();
  final Stopwatch _receiptClock = Stopwatch()..start();
  final Map<String, DevicePosition?> _earableSides = {};
  List<_EarablePreviewSource> _earableSources = [];
  WearablesProvider? _wearablesProvider;
  SensorRecorderProvider? _recorderProvider;
  ElasTechBleDiagnosticController? _elastech;
  PolarSdkController? _polar;
  StreamSubscription<ElasTechBleNotification>? _elastechSubscription;
  StreamSubscription<Map<String, dynamic>>? _polarSubscription;
  LanPreviewServer? _server;
  Future<void>? _initializing;
  Timer? _networkRefresh;
  LanPreviewState _state = LanPreviewState.disabled;
  bool _enabled = false;
  bool _attached = false;
  bool _disposed = false;
  String? _token;
  String? _host;
  String? _error;

  LanPreviewState get state => _state;
  bool get enabled => _enabled;
  String? get error => _error;
  String? get token => _token;
  String? get host => _host;
  int get clientCount => _server?.clientCount ?? 0;
  int get port => _server?.port ?? _port;
  String? get url {
    final host = _host;
    final token = _token;
    if (host == null || token == null || _server == null) return null;
    return Uri(
      scheme: 'http',
      host: host,
      port: _server!.port,
      path: '/',
      queryParameters: {'token': token},
    ).toString();
  }

  Future<void> initialize() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    if (!supported) return;
    final preferences = await SharedPreferences.getInstance();
    if (_disposed) return;
    _enabled = preferences.getBool(_enabledKey) ?? false;
    _token = preferences.getString(_tokenKey);
    if (_token == null || _token!.length < 32) {
      _token = _newToken();
      await preferences.setString(_tokenKey, _token!);
    }
    _notify();
    if (_enabled) await _start();
  }

  Future<void> setEnabled(bool value) async {
    await initialize();
    if (!supported ||
        _disposed ||
        value == _enabled && _state != LanPreviewState.error) {
      return;
    }
    _enabled = value;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_enabledKey, value);
    if (value) {
      await _start();
    } else {
      await _stop();
    }
  }

  Future<void> regenerateToken() async {
    await initialize();
    if (!supported || _disposed) return;
    _token = _newToken();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_tokenKey, _token!);
    if (_enabled) {
      await _start();
    } else {
      _notify();
    }
  }

  void updateSources({
    required WearablesProvider wearablesProvider,
    required SensorRecorderProvider recorderProvider,
    required ElasTechBleDiagnosticController elastech,
  }) {
    if (!supported || _disposed) return;
    final changed = !identical(_wearablesProvider, wearablesProvider) ||
        !identical(_recorderProvider, recorderProvider) ||
        !identical(_elastech, elastech);
    _wearablesProvider = wearablesProvider;
    _recorderProvider = recorderProvider;
    _elastech = elastech;
    if (changed && _attached) {
      _detachSources();
      _polar = null;
      _attachSources();
    } else if (_attached) {
      _refreshEarableSources();
    }
  }

  Future<void> _start() async {
    if (!supported || _disposed) return;
    await _stop(notify: false);
    _state = LanPreviewState.starting;
    _error = null;
    _notify();
    try {
      final token = _token ??= _newToken();
      final server = LanPreviewServer(
        token: token,
        assets: await LanPreviewAssets.load(),
      );
      if (_disposed) return;
      server.snapshotSupplier = _takeSnapshot;
      server.onClientCountChanged = _clientCountChanged;
      await server.start(port: _port);
      _server = server;
      await _refreshNetworkAddress();
      _state = LanPreviewState.running;
      _networkRefresh = Timer.periodic(
        const Duration(seconds: 5),
        (_) => unawaited(_refreshNetworkAddress()),
      );
      _notify();
    } catch (caught) {
      _state = LanPreviewState.error;
      _error = caught.toString();
      _detachSources();
      await _server?.stop();
      _server = null;
      _notify();
    }
  }

  Future<void> _stop({bool notify = true}) async {
    _networkRefresh?.cancel();
    _networkRefresh = null;
    final server = _server;
    _server = null;
    if (server != null) await server.stop();
    _detachSources();
    _state = LanPreviewState.disabled;
    if (notify) _notify();
  }

  Future<void> _refreshNetworkAddress() async {
    final host = await resolveCurrentDeviceIpAddress();
    if (_disposed) return;
    if (_host != host) {
      _host = host;
      _notify();
    }
  }

  void _clientCountChanged(int count) {
    if (_disposed) return;
    if (count > 0) {
      _attachSources();
    } else {
      _detachSources();
    }
    _notify();
  }

  void _attachSources() {
    if (_attached || _disposed || _server == null) return;
    _attached = true;
    _buffer.clear();
    final elastech = _elastech;
    final polar = _polar ??= _recorderProvider?.polarSdk;
    if (elastech != null) {
      _elastechSubscription = elastech.notificationStream.listen(
        _buffer.acceptElasTech,
        onError: (_) {},
      );
    }
    if (polar != null) {
      _polarSubscription = polar.lanPreviewEventStream.listen(
        _buffer.acceptPolar,
        onError: (_) {},
      );
      unawaited(polar.setLanWaveformPreview(true));
    }
    _refreshEarableSources();
  }

  void _detachSources() {
    if (!_attached && _earableSources.isEmpty) return;
    _attached = false;
    unawaited(_elastechSubscription?.cancel());
    unawaited(_polarSubscription?.cancel());
    _elastechSubscription = null;
    _polarSubscription = null;
    unawaited(_polar?.setLanWaveformPreview(false));
    _cancelEarableSources();
    _buffer.clear();
  }

  void _refreshEarableSources() {
    if (!_attached) return;
    final wearables = _wearablesProvider?.wearables ?? const <Wearable>[];
    final selected = <({Wearable wearable, Sensor sensor})>[];
    for (final wearable in wearables) {
      if (!wearable.hasCapability<StereoDevice>() ||
          !wearable.hasCapability<SensorManager>()) {
        continue;
      }
      final sensors = wearable.requireCapability<SensorManager>().sensors;
      final sensor = _selectPreviewSensor(sensors);
      if (sensor != null) selected.add((wearable: wearable, sensor: sensor));
      _resolveSide(wearable);
    }
    final unchanged = selected.length == _earableSources.length &&
        [
          for (var index = 0; index < selected.length; index++)
            identical(
                  selected[index].wearable,
                  _earableSources[index].wearable,
                ) &&
                identical(
                  selected[index].sensor,
                  _earableSources[index].sensor,
                ),
        ].every((value) => value);
    if (unchanged) return;
    _cancelEarableSources();
    _earableSources = [
      for (var index = 0; index < selected.length; index++)
        _EarablePreviewSource(
          wearable: selected[index].wearable,
          sensor: selected[index].sensor,
          previewKey: 'earable_${index + 1}',
        ),
    ];
    for (final source in _earableSources) {
      source.subscription = SensorStreams.shared(
        wearable: source.wearable,
        sensor: source.sensor,
      ).listen(
        (value) => _buffer.acceptEarable(
          source.previewKey,
          value,
          hostMonotonicNs: _receiptClock.elapsed.inMicroseconds * 1000,
          hostUnixNs: DateTime.now().microsecondsSinceEpoch * 1000,
        ),
        onError: (_) {},
      );
    }
  }

  static Sensor? _selectPreviewSensor(List<Sensor> sensors) {
    final candidates = sensors.where(
      (sensor) =>
          sensor.axisCount > 0 &&
          !sensor.sensorName.toLowerCase().contains('mic'),
    );
    if (candidates.isEmpty) return null;
    for (final keyword in ['ppg', 'imu', 'acc']) {
      for (final sensor in candidates) {
        if (sensor.sensorName.toLowerCase().contains(keyword)) return sensor;
      }
    }
    return candidates.first;
  }

  void _resolveSide(Wearable wearable) {
    if (_earableSides.containsKey(wearable.deviceId)) return;
    _earableSides[wearable.deviceId] = null;
    unawaited(
      wearable.requireCapability<StereoDevice>().position.then((position) {
        if (!_disposed) _earableSides[wearable.deviceId] = position;
      }).catchError((Object _) {}),
    );
  }

  void _cancelEarableSources() {
    for (final source in _earableSources) {
      unawaited(source.subscription?.cancel());
    }
    _earableSources = [];
  }

  Map<String, Object?> _takeSnapshot() {
    final elastech = _elastech;
    final polar = _polar;
    return {
      'sent_host_unix_ns':
          (DateTime.now().microsecondsSinceEpoch * 1000).toString(),
      'recording': _recorderProvider?.isRecording ?? false,
      'dropped_samples': _buffer.droppedSamples,
      'elastech': {
        'connected': elastech?.connected ?? false,
        'connecting': elastech?.connecting ?? false,
        'notification_ready': elastech?.notificationReady ?? false,
        'connection_segment': elastech?.connectionSegment ?? 0,
        'samples': _buffer.takeElasTech(),
      },
      'polar': {
        'connected': polar?.connected ?? false,
        'connecting': polar?.connecting ?? false,
        'reconnecting': polar?.reconnecting ?? false,
        'connection_segment': polar?.connectionSegment ?? 0,
        'battery': polar?.battery,
        'heart_rate': _buffer.latestHeartRate,
        'stream_states': {
          if (polar != null)
            for (final entry in polar.streamStates.entries)
              entry.key: {'state': entry.value['state']},
        },
        'ecg': _buffer.takePolarEcg(),
        'acc': _buffer.takePolarAcc(),
      },
      'openearable': [
        for (final source in _earableSources)
          {
            'preview_key': source.previewKey,
            'connected': true,
            'side': _earableSides[source.wearable.deviceId]?.name,
            'sensor': {
              'name': source.sensor.sensorName,
              'title': source.sensor.chartTitle,
              'timestamp_exponent': source.sensor.timestampExponent,
              'axes': source.sensor.axisNames,
              'units': source.sensor.axisUnits,
            },
            'samples': _buffer.takeEarable(source.previewKey),
          },
      ],
    };
  }

  static String _newToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _networkRefresh?.cancel();
    _detachSources();
    unawaited(_server?.stop());
    _server = null;
    super.dispose();
  }
}

class _EarablePreviewSource {
  _EarablePreviewSource({
    required this.wearable,
    required this.sensor,
    required this.previewKey,
  });

  final Wearable wearable;
  final Sensor sensor;
  final String previewKey;
  // Cancelled centrally when selection changes or the last browser leaves.
  // ignore: cancel_subscriptions
  StreamSubscription<SensorValue>? subscription;
}
