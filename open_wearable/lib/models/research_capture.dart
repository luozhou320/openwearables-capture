import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart' hide logger;

import 'logger.dart';
import 'capture_telemetry.dart';
import 'capture_session_clock.dart';
import 'elastech_ble_diagnostic.dart';
import 'polar_heart_rate_stats.dart';
import 'session_sync_status.dart';

export 'elastech_frame_decoder.dart' show ElasTechFrameDecoder;

/// Saves wearable samples, ElasTech BLE frames and markers on a shared host clock.
///
/// These timestamps describe receipt by the app. The wearables still have
/// independent sampling clocks.
class ResearchCapture {
  ResearchCapture._(
    this._bleInput,
    this._ownsBleInput,
    this._sink,
    this._onStatusChanged,
    this._directory,
    this._telemetry,
    this._demo,
    this._metadata,
    this._clock,
  );

  final String _directory;
  final CaptureTelemetry? _telemetry;
  final bool _demo;
  final Map<String, Object?> _metadata;

  final ElasTechBleDiagnosticController? _bleInput;
  final bool _ownsBleInput;
  final IOSink _sink;
  final Map<String, IOSink> _polarWaveformSinks = {};
  final VoidCallback _onStatusChanged;
  final CaptureSessionClock _clock;
  final SessionSyncStatus _fallbackSync = SessionSyncStatus();
  SessionSyncStatus get synchronization =>
      _telemetry?.synchronization ?? _fallbackSync;
  final Map<String, int> _wearableSegments = {};
  final Map<String, int> _lastDeviceTimes = {};
  final List<Map<String, Object?>> _clockAnchors = [];
  final Map<String, Object?> _timeSyncResults = {};
  final Map<String, Object?> _audioSummary = {};
  final Map<String, int> _lastAudioEventSequence = {};
  int _beltReceivedIndex = 0;
  final Completer<void> _firstFrame = Completer<void>();

  StreamSubscription<ElasTechBleNotification>? _bleData;
  String? _bleError;
  Timer? _signalCheck;
  Future<void>? _closing;
  int? _lastFrameUs;
  bool _bleEnded = false;
  bool _signalPaused = false;
  bool _writeFailed = false;
  final Map<String, int> _receivedSampleCounts = {};
  final Set<String> _definedSensors = {};
  String status = 'Waiting for ElasTech data';

  /// Attaches to Smart-H over BLE and waits for a valid session frame.
  static Future<ResearchCapture> start(
    String directory,
    VoidCallback onStatusChanged, {
    bool captureElasTechBle = true,
    CaptureTelemetry? telemetry,
    bool demo = false,
    Map<String, Object?> metadata = const {},
    CaptureSessionClock? clock,
    ElasTechBleDiagnosticController? bleInput,
  }) async {
    if (demo && captureElasTechBle) {
      throw ArgumentError('Synthetic replay cannot open physical BLE input.');
    }
    if (captureElasTechBle &&
        bleInput != null &&
        (!bleInput.connected || !bleInput.notificationReady)) {
      throw StateError(
          'Connect the ElasTech belt in Devices and wait for BLE data.');
    }
    final sessionClock = clock ?? CaptureSessionClock();
    telemetry?.reset(isDemo: demo, clock: sessionClock);
    final file = await File(
      '$directory/research_observations.csv',
    ).create(exclusive: true);
    final capture = ResearchCapture._(
      captureElasTechBle ? bleInput ?? ElasTechBleDiagnosticController() : null,
      captureElasTechBle && bleInput == null,
      file.openWrite(),
      onStatusChanged,
      directory,
      telemetry,
      demo,
      Map<String, Object?>.from(metadata),
      sessionClock,
    );
    capture._initializeSink();
    for (final input in metadata['expected_inputs'] as List? ?? const []) {
      final entry = input as Map;
      capture.synchronization
          .expect(entry['key'] as String, entry['label'] as String);
    }
    try {
      if (capture._bleInput != null) {
        await capture._listen();
      } else {
        capture.status = 'Recording wearable observations';
      }
      await capture._writeManifest('recording');
      return capture;
    } catch (_) {
      await capture.close().catchError((Object error) {
        logger.w('Could not close research capture', error: error);
      });
      rethrow;
    }
  }

  Future<void> _listen() async {
    final ble = _bleInput!;
    if (!_ownsBleInput && (!ble.connected || !ble.notificationReady)) {
      throw StateError(
          'Connect the ElasTech belt in Devices and wait for BLE data.');
    }
    _bleData = ble.notificationStream.listen(
      _onNotification,
      onError: (Object error) => _onBleEnded(
        error is StateError ? error.message : error.toString(),
      ),
      onDone: () => _onBleEnded('ElasTech BLE input ended'),
    );
    if (_ownsBleInput) await ble.connectSmartH();
    await _firstFrame.future.timeout(
      Duration(seconds: _ownsBleInput ? 20 : 5),
      onTimeout: () => throw StateError(
        'No valid ElasTech data. Keep the belt powered on and press M.',
      ),
    );
    if (_bleError case final error?) throw StateError(error);
    if (_writeFailed) throw StateError('Research data write failed.');
    _signalCheck = Timer.periodic(const Duration(seconds: 1), (_) {
      final lastFrameUs = _lastFrameUs;
      if (!_bleEnded &&
          !_signalPaused &&
          lastFrameUs != null &&
          _clock.elapsedMicroseconds - lastFrameUs > 2000000) {
        _signalPaused = true;
        mark('elastech_gap');
        _updateStatus('ElasTech data paused');
      }
    });
  }

  void _initializeSink() {
    unawaited(
      _sink.done.catchError((Object error) {
        _writeFailed = true;
        _telemetry?.reportError('Research data write failed: $error');
        _updateStatus('Research data write failed');
        if (_bleInput != null && !_firstFrame.isCompleted) {
          _firstFrame.complete();
        }
      }),
    );
    _sink.writeln(
      'elapsed_us,host_utc_us,event,device,stretch_raw,rate_field_raw,'
      'frame_hex,heart_rate_bpm,rr_intervals_ms,sensor,device_timestamp,'
      'timestamp_exponent,received_sample_index,values_json,connection_segment',
    );
    mark('session_start');
  }

  void _onNotification(ElasTechBleNotification notification) {
    if (_bleEnded || _closing != null) return;
    final elapsedUs = _clock.elapsedMicroseconds;
    final utcUs = DateTime.now().microsecondsSinceEpoch;
    final rawNotificationHex = notification.rawBytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    for (final (frameIndex, frame) in notification.frames.indexed) {
      _lastFrameUs = elapsedUs;
      if (_signalPaused) {
        _signalPaused = false;
        _write(elapsedUs, utcUs, 'elastech_resumed');
      }
      _write(
        elapsedUs,
        utcUs,
        'elastech_frame',
        stretch: (frame[1] << 8) | frame[2],
        rate: frame[3],
        frame:
            frame.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
        receivedSampleIndex: _beltReceivedIndex++,
        valuesJson: jsonEncode({
          'ble_notification_index': notification.notificationIndex,
          'frames_in_notification': notification.frames.length,
          'frame_index_in_notification': frameIndex,
          'raw_notification_hex': rawNotificationHex,
          'raw_notification_byte_count': notification.rawBytes.length,
          'host_monotonic_ns': notification.hostMonotonicNs,
          'host_unix_ns': notification.hostUnixNs,
          'index_is_hardware_sequence': false,
          'sample_time_known': false,
        }),
        connectionSegment: notification.connectionSegment,
      );
      _received('elastech', elapsedUs);
      _telemetry?.observe(
        'ElasTech BLE',
        'ELASTECH',
        [(frame[1] << 8) | frame[2]],
        elapsedUs: elapsedUs,
        rateFieldRaw: frame[3],
      );
      if (!_firstFrame.isCompleted) _firstFrame.complete();
      _updateStatus('Receiving ElasTech data');
    }
  }

  void _onBleEnded(String message) {
    if (_bleEnded || _closing != null) return;
    _bleEnded = true;
    _bleError = message;
    if (!_firstFrame.isCompleted) {
      _firstFrame.complete();
    }
    mark('elastech_disconnected');
    _telemetry?.reportError(message);
    _updateStatus(message);
  }

  /// Logs the observed Polar packet while leaving the upstream stream intact.
  SensorValue observePolar(String device, SensorValue value) {
    final elapsedUs = _clock.elapsedMicroseconds;
    final utcUs = DateTime.now().microsecondsSinceEpoch;
    if (value is HeartRateSensorValue) {
      _write(
        elapsedUs,
        utcUs,
        'polar_hr',
        device: device,
        bpm: value.heartRateBpm,
      );
    } else if (value is HeartRateVariabilitySensorValue) {
      _write(
        elapsedUs,
        utcUs,
        'polar_rr',
        device: device,
        rr: value.rrIntervalsMs.join(';'),
      );
    }
    return value;
  }

  /// Preserves source timestamps alongside receipt time for every sensor.
  /// The index counts received samples only and is not a hardware sequence.
  SensorValue observeSensor(String device, Sensor sensor, SensorValue value) {
    if (_closing != null || _writeFailed) return value;
    if (_demo) {
      throw StateError('Physical sensor input is disabled in demo sessions.');
    }
    final key = jsonEncode([device, sensor.sensorName, sensor.axisNames]);
    final previousTimestamp = _lastDeviceTimes[key];
    if (previousTimestamp != null && value.timestamp < previousTimestamp) {
      beginWearableSegment(device, reason: 'source_timestamp_regression');
    }
    _lastDeviceTimes[key] = value.timestamp;
    final elapsedUs = _clock.elapsedMicroseconds;
    final utcUs = DateTime.now().microsecondsSinceEpoch;
    if (_definedSensors.add(key)) {
      _write(
        elapsedUs,
        utcUs,
        'sensor_definition',
        device: device,
        sensor: sensor.sensorName,
        timestampExponent: sensor.timestampExponent,
        valuesJson: jsonEncode({
          'axes': sensor.axisNames,
          'units': sensor.axisUnits,
          'microphone_encoding': sensor.sensorName == 'MICROPHONE'
              ? 'signed PCM16 converted from schema uint16 bit patterns'
              : null,
        }),
      );
    }
    final index = _receivedSampleCounts.update(
      key,
      (count) => count + 1,
      ifAbsent: () => 0,
    );
    var values = value.valueStrings;
    if (sensor.sensorName == 'MICROPHONE') {
      // Firmware publishes uint16 bit patterns; do not mistake negatives for
      // large positive ADC levels in the research export.
      values = values.map((text) {
        final number = num.tryParse(text);
        if (number == null ||
            !number.isFinite ||
            number != number.round() ||
            number < 0 ||
            number > 65535) {
          return text;
        }
        return number.toInt().toSigned(16).toString();
      }).toList();
    }
    _write(
      elapsedUs,
      utcUs,
      'sensor_sample',
      device: device,
      sensor: sensor.sensorName,
      deviceTimestamp: value.timestamp,
      timestampExponent: sensor.timestampExponent,
      receivedSampleIndex: index,
      valuesJson: jsonEncode(values),
      connectionSegment: _wearableSegments[device] ?? 1,
    );
    _received('wearable:$device', elapsedUs);
    _telemetry?.observe(
      device,
      sensor.sensorName,
      values.map(num.tryParse).whereType<num>(),
      elapsedUs: elapsedUs,
    );
    if (value is HeartRateSensorValue ||
        value is HeartRateVariabilitySensorValue) {
      observePolar(device, value);
    }
    return value;
  }

  /// Saves official SDK batches, including raw RR ticks and unmodified ECG times.
  /// Synthetic fixtures are accepted only in an explicitly synthetic session.
  void observeExternal(Map<String, dynamic> event) {
    if (_closing != null || _writeFailed) return;
    final synthetic = event['source'] == 'synthetic_demo';
    if (synthetic != _demo) {
      throw StateError('Cannot mix synthetic and physical data in a session.');
    }
    if (event['stale_stream_event'] == true) {
      recordTimingEvent('polar_sdk_stale_event', event);
      return;
    }
    final device = event['device']?.toString() ?? 'Polar H10';
    final type = event['event']?.toString() ?? 'unknown';
    final samples = event['samples'] as List? ?? const [];
    if (type == 'hr') {
      for (final raw in samples) {
        final sample = raw as Map;
        final bpm = sample['bpm'] as int?;
        final elapsedUs = _clock.elapsedMicroseconds;
        _received('polar:HR', elapsedUs);
        _write(
          elapsedUs,
          DateTime.now().microsecondsSinceEpoch,
          'polar_sdk_hr',
          device: device,
          bpm: bpm,
          rr: (sample['rr_ms'] as List? ?? []).join(';'),
          valuesJson: jsonEncode({
            ...event,
            'samples': [sample],
          }),
        );
        _telemetry?.polarHeartRate.observe(
          PolarHeartRateStats.validBpm(sample),
          Duration(microseconds: elapsedUs),
          event['connection_segment'] as int? ?? 0,
        );
        if (bpm != null) {
          _telemetry?.observe(device, 'HR', [bpm], elapsedUs: elapsedUs);
        }
      }
    } else if (type == 'ecg' || type == 'acc') {
      if (samples.isNotEmpty) _writePolarBatch(type, device, event, samples);
    } else {
      final elapsedUs = _clock.elapsedMicroseconds;
      _write(
        elapsedUs,
        DateTime.now().microsecondsSinceEpoch,
        'polar_sdk_$type',
        device: device,
        valuesJson: jsonEncode(event),
      );
      if (type == 'demo_sample') {
        _telemetry?.observe(
          device,
          event['sensor'] as String,
          (event['values'] as List).whereType<num>(),
          elapsedUs: elapsedUs,
          rateFieldRaw: event['rate_field_raw'] as int?,
        );
      } else if (type == 'stream_state') {
        final key = 'polar:${event['stream']}';
        if (event['state'] == 'delayed' || event['state'] == 'failed') {
          synchronization.warnings[key] =
              event['message']?.toString() ?? 'Waiting for ${event['stream']}';
        } else if (event['state'] == 'receiving' ||
            event['state'] == 'stopped') {
          synchronization.warnings.remove(key);
        }
        _onStatusChanged();
      } else if (type == 'disconnected') {
        _telemetry?.polarHeartRate.breakContinuity();
        _telemetry?.reportError('Polar disconnected during recording: $device');
      } else if (type == 'connection_lost') {
        _telemetry?.polarHeartRate.breakContinuity();
        _telemetry
            ?.reportError('Polar connection lost during recording: $device');
      } else if (type == 'time_set' && event['ok'] != true) {
        _telemetry?.reportError('Polar device time was not set');
      } else if (type == 'error') {
        _telemetry
            ?.reportError(event['message']?.toString() ?? 'Polar stream error');
      }
    }
  }

  void _writePolarBatch(
    String type,
    String device,
    Map<String, dynamic> event,
    List<dynamic> samples,
  ) {
    final elapsedUs = _clock.elapsedMicroseconds;
    final utcUs = DateTime.now().microsecondsSinceEpoch;
    _received('polar:${type.toUpperCase()}', elapsedUs);
    final signalColumns = type == 'ecg' ? 'ecg_uv' : 'x_mg,y_mg,z_mg';
    final signalKeys = type == 'ecg' ? ['uv'] : ['x_mg', 'y_mg', 'z_mg'];
    final waveformFile = 'polar_$type.csv';
    final batch = {
      'connection_segment': event['connection_segment'],
      'batch_index': event['batch_index'],
      'n': samples.length,
      'first_timestamp_ns': (samples.first as Map)['timestamp_ns'],
      'last_timestamp_ns': (samples.last as Map)['timestamp_ns'],
      'host_monotonic_ns': event['host_monotonic_ns'],
      'host_unix_ns': event['host_unix_ns'],
    };
    final prefix = [
      elapsedUs,
      event['host_monotonic_ns'],
      event['host_unix_ns'],
      event['connection_segment'],
      event['batch_index'],
    ];
    try {
      final sink = _polarWaveformSinks.putIfAbsent(waveformFile, () {
        final file = File('$_directory/$waveformFile');
        // Open once, before writing this batch, without racing the session close.
        file.createSync(exclusive: true);
        final sink = file.openWrite();
        unawaited(
          sink.done.catchError((Object error) {
            _reportPolarWriteFailure(waveformFile, error);
          }),
        );
        sink.writeln(
          'elapsed_us,host_monotonic_ns,host_unix_ns,connection_segment,'
          'batch_index,sample_index,device_timestamp_ns,$signalColumns',
        );
        return sink;
      });
      final rows = StringBuffer();
      for (final (index, raw) in samples.indexed) {
        final sample = raw as Map;
        final fields = [
          ...prefix,
          index,
          sample['timestamp_ns'],
          for (final key in signalKeys) sample[key],
        ];
        rows.writeln(fields.map((value) => value ?? '').join(','));
      }
      sink.write(rows);
    } on FileSystemException catch (error) {
      _reportPolarWriteFailure(waveformFile, error);
      return;
    }
    _write(
      elapsedUs,
      utcUs,
      'polar_sdk_${type}_batch',
      device: device,
      valuesJson: jsonEncode(batch),
    );
    _telemetry?.observe(
      device,
      type.toUpperCase(),
      samples.cast<Map>().map((sample) {
        if (type == 'ecg') return sample['uv'] as num;
        final x = sample['x_mg'] as num;
        final y = sample['y_mg'] as num;
        final z = sample['z_mg'] as num;
        return math.sqrt(x * x + y * y + z * z);
      }),
      samples: samples.length,
      elapsedUs: elapsedUs,
    );
  }

  void _reportPolarWriteFailure(String file, Object error) {
    _writeFailed = true;
    _telemetry?.reportError('Polar waveform write failed ($file): $error');
    _updateStatus('Research data write failed');
  }

  /// Records Android and Dart clock readings with the channel round-trip bounds.
  Future<void> recordClockAnchor(
    String label,
    Future<Map<String, dynamic>> Function() readAnchor,
  ) async {
    if (_closing != null || _writeFailed) return;
    final before = _clock.elapsedMicroseconds;
    try {
      final anchor = await readAnchor();
      final after = _clock.elapsedMicroseconds;
      _write(
        after,
        DateTime.now().microsecondsSinceEpoch,
        'clock_anchor',
        valuesJson: jsonEncode({
          'label': label,
          'elapsed_us_before': before,
          'elapsed_us_after': after,
          ...anchor,
        }),
      );
      _clockAnchors.add({
        'label': label,
        'elapsed_us_before': before,
        'elapsed_us_after': after,
        ...anchor,
      });
    } catch (error) {
      _write(
        _clock.elapsedMicroseconds,
        DateTime.now().microsecondsSinceEpoch,
        'clock_anchor_failed',
        valuesJson: jsonEncode({'label': label, 'error': error.toString()}),
      );
    }
  }

  Future<void> _writeManifest(String state) async {
    final data = {
      'schema_version': 4,
      'session_id': _directory.split(Platform.pathSeparator).last,
      'created_utc': _clock.startedUtc.toIso8601String(),
      'updated_utc': DateTime.now().toUtc().toIso8601String(),
      'state': state,
      'data_source': _demo ? 'synthetic_demo' : 'physical_devices',
      'elastech_transport': _bleInput == null ? null : 'ble_smart_h_ffe1',
      'elapsed_us': _clock.elapsedMicroseconds,
      'clock_notes': {
        'elapsed_us':
            'Shared session monotonic receipt clock, including input startup; also used by received_streams',
        'elapsed_clock_domain': CaptureSessionClock.domain,
        'elapsed_origin_utc': _clock.startedUtc.toIso8601String(),
        'received_streams_elapsed_us':
            'Exact CSV observation stamps on elapsed_clock_domain',
        'device_timestamp':
            'SDK source timestamp; use the saved exponent and device clock domain',
        'host_monotonic_ns':
            'Android SystemClock.elapsedRealtimeNanos (CLOCK_BOOTTIME), read in native code at the Polar SDK batch or ElasTech BLE notification callback',
        'host_unix_ns':
            'Android System.currentTimeMillis at the same moment, millisecond resolution',
        'elastech_notification':
            'BLE frames retain their native notification receipt timestamps and connection segment; multiple frames in one notification share those receipt times, and neither notification nor received-sample indices are hardware sequences',
        'clock_anchor':
            'Rows pairing elapsed_us with host_monotonic_ns and host_unix_ns; use them to map between clock domains',
        'polar_device_timestamp_ns':
            'Polar SDK timestamp, ns since 2000-01-01 on the sensor clock set by setLocalTime (local wall time per Polar docs, unverified on hardware); see polar_sdk_time_set rows',
        'polar_connection_segment':
            'Increments on every (re)connection; device timestamps are only continuous within one segment',
        'polar_rr_raw_1024':
            'RR duration in 1/1024 seconds, not absolute beat time',
        'cross_device_accuracy': null,
      },
      'configuration': _metadata,
      'synchronization': {
        ...synchronization.toJson(),
        'clock_anchors': _clockAnchors,
        'wearable_connection_segments': _wearableSegments,
        'latest_wearable_time_measurements': _timeSyncResults,
        'audio': _audioSummary,
        'raw_timestamps_preserved': true,
        'alignment_tool':
            'tools/align_session.py (derived estimates; explicit physical-reference calibration required)',
      },
      'received_streams': _telemetry?.summary ?? [],
      'write_failed': _writeFailed,
      'files': (await Directory(_directory)
              .list()
              .where((entry) => entry is File)
              .toList())
          .map((entry) => entry.path.split(Platform.pathSeparator).last)
          .where((name) => !name.endsWith('.tmp'))
          .toSet()
          .union({'session.json'}).toList(),
      'last_error': _telemetry?.error,
    };
    final temporary = File('$_directory/session.json.tmp');
    await temporary.writeAsString(
      const JsonEncoder.withIndent('  ').convert(data),
      flush: true,
    );
    await temporary.rename('$_directory/session.json');
  }

  void updateConfiguration(String key, Object? value) {
    if (_closing == null) _metadata[key] = value;
  }

  void recordTimingEvent(
    String event,
    Map<String, Object?> data, {
    String? device,
  }) {
    _write(
      _clock.elapsedMicroseconds,
      DateTime.now().microsecondsSinceEpoch,
      event,
      device: device,
      valuesJson: jsonEncode(data),
    );
  }

  void beginWearableSegment(String device, {required String reason}) {
    _wearableSegments.update(device, (n) => n + 1, ifAbsent: () => 1);
    _lastDeviceTimes
        .removeWhere((key, _) => (jsonDecode(key) as List).first == device);
    recordTimingEvent(
      'wearable_clock_segment',
      {
        'connection_segment': _wearableSegments[device],
        'reason': reason,
      },
      device: device,
    );
  }

  void recordWearableTimeMeasurement(
    String device,
    Map<String, Object?> result,
  ) {
    final data = {
      'connection_segment': _wearableSegments[device] ?? 1,
      ...result,
    };
    _timeSyncResults[device] = data;
    recordTimingEvent('wearable_time_measurement', data, device: device);
  }

  void observeAudioTiming(Map<String, dynamic> event) {
    if (_closing != null || _demo) return;
    final path = event['recording_path']?.toString();
    if (path == null || !path.startsWith('$_directory/')) return;
    final recordId = event['record_id']?.toString();
    final sequence = event['event_sequence'] as int?;
    if (recordId != null && sequence != null) {
      if (sequence <= (_lastAudioEventSequence[recordId] ?? -1)) return;
      _lastAudioEventSequence[recordId] = sequence;
    }
    final data = Map<String, Object?>.from(event)
      ..['recording_path'] = path.split('/').last;
    final key = '${event['record_id']}:${event['segment']}';
    final previous = _audioSummary[key] as Map? ?? const {};
    _audioSummary[key] = {
      ...previous,
      ...data,
      if (event['event'] == 'audio_timestamp_anchor') 'latest_anchor': data,
      if (event['invalidates_segment'] == true) 'mapping_invalidated': true,
    };
    if (event['event'] == 'audio_timing_unavailable') {
      synchronization.warnings['audio:$key'] =
          'Audio sample timing unavailable for segment ${event['segment']}.';
    } else if (event['event'] == 'audio_timestamp_anchor' &&
        previous['mapping_invalidated'] != true) {
      synchronization.warnings.remove('audio:$key');
    }
    if (event['write_error'] != null) {
      _telemetry
          ?.reportError('Audio file write failed: ${event['write_error']}');
    }
    recordTimingEvent(event['event'].toString(), data, device: 'audio');
    final frames = event['file_frames_written'] as num? ??
        event['frames_written'] as num? ??
        0;
    if (frames > 0 || event['event'] == 'audio_timestamp_anchor') {
      _received('audio', _clock.elapsedMicroseconds);
    }
  }

  void _received(String key, int elapsedUs) {
    if (synchronization.received(key, elapsedUs)) {
      _write(
        elapsedUs,
        DateTime.now().microsecondsSinceEpoch,
        'all_inputs_first_seen',
        valuesJson: jsonEncode({
          'elapsed_us': elapsedUs,
          'means':
              'All requested inputs delivered observations; sampling alignment remains unverified',
        }),
      );
      _onStatusChanged();
    }
  }

  /// Records an event on the same observation clock as the incoming packets.
  void mark(String event, {String? device}) => _write(
        _clock.elapsedMicroseconds,
        DateTime.now().microsecondsSinceEpoch,
        event,
        device: device,
      );

  void _write(
    int elapsedUs,
    int utcUs,
    String event, {
    String? device,
    int? stretch,
    int? rate,
    String? frame,
    int? bpm,
    String? rr,
    String? sensor,
    int? deviceTimestamp,
    int? timestampExponent,
    int? receivedSampleIndex,
    String? valuesJson,
    int? connectionSegment,
  }) {
    if (_closing != null || _writeFailed) return;
    final fields = [
      elapsedUs,
      utcUs,
      event,
      device,
      stretch,
      rate,
      frame,
      bpm,
      rr,
      sensor,
      deviceTimestamp,
      timestampExponent,
      receivedSampleIndex,
      valuesJson,
      connectionSegment,
    ];
    _sink.writeln(
      fields.map((value) {
        if (value is String) return '"${value.replaceAll('"', '""')}"';
        return value?.toString() ?? '';
      }).join(','),
    );
  }

  void _updateStatus(String message) {
    if (status == message || _closing != null) return;
    if (_writeFailed && message != 'Research data write failed') return;
    status = message;
    _onStatusChanged();
  }

  /// Flushes the session files and releases its BLE subscription.
  Future<void> close() {
    if (_closing case final closing?) return closing;
    mark('session_stop');
    return _closing = _close();
  }

  Future<void> _close() async {
    _signalCheck?.cancel();
    try {
      await _bleData?.cancel();
    } finally {
      try {
        if (_ownsBleInput) {
          await _bleInput!.disconnect();
          _bleInput.dispose();
        }
      } finally {
        try {
          await _sink.flush();
        } finally {
          try {
            await _sink.close();
          } finally {
            for (final entry in _polarWaveformSinks.entries) {
              try {
                try {
                  await entry.value.flush();
                } finally {
                  await entry.value.close();
                }
              } catch (error) {
                _reportPolarWriteFailure(entry.key, error);
              }
            }
            _telemetry?.finish();
            try {
              await _writeManifest(
                _writeFailed
                    ? 'write_failed'
                    : _telemetry?.error != null
                        ? 'completed_with_errors'
                        : synchronization.waiting.isNotEmpty
                            ? 'completed_with_missing_inputs'
                            : 'completed',
              );
            } finally {
              _clock.stop();
            }
          }
        }
      }
    }
  }
}
