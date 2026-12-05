import 'dart:async';

import 'package:open_earable_flutter/open_earable_flutter.dart';

typedef SdTimingEvent = void Function(
  String event,
  Map<String, Object?> details,
  String deviceId,
);

/// Uses the existing SD flags and filename prefix. BLE remains preview only.
/// A configuration acknowledgement is never treated as proof of an SD write.
class EarableSdSession {
  EarableSdSession({
    required this.sessionTag,
    required this.onEvent,
    this.settleDuration = const Duration(milliseconds: 400),
  });

  final String sessionTag;
  final SdTimingEvent onEvent;
  // Firmware debounces file rotation for 300 ms. This wait allows rotation;
  // it does not prove that the card flushed successfully.
  final Duration settleDuration;
  final Map<String, _SdDevice> _devices = {};

  static bool supports(Wearable device) =>
      device.hasCapability<EdgeRecorderManager>() &&
      device.hasCapability<SensorConfigurationManager>();

  bool get isNotEmpty => _devices.isNotEmpty;
  bool contains(String deviceId) => _devices.containsKey(deviceId);
  List<Map<String, Object?>> get metadata =>
      _devices.values.map((device) => device.metadata).toList();

  /// Finalizes any earlier on-device file before changing its prefix or clock.
  /// Rates and BLE choices come from fresh device state, never from a preset.
  Future<void> prepare(
    Iterable<Wearable> wearables, {
    Map<String, Map<SensorConfiguration, SensorConfigurationValue>> selections =
        const {},
  }) async {
    final supported = wearables.where(supports).toList(growable: false);
    if (supported.isEmpty) return;

    final prepared = await Future.wait([
      for (var i = 0; i < supported.length; i++)
        _prepareDevice(
          supported[i],
          ordinal: i + 1,
          selections: selections,
        ),
    ]);
    for (final device in prepared) {
      _devices[device.id] = device;
    }
  }

  Future<_SdDevice> _prepareDevice(
    Wearable wearable, {
    required int ordinal,
    required Map<String, Map<SensorConfiguration, SensorConfigurationValue>>
        selections,
  }) async {
    final reader = wearable.getCapability<SensorConfigurationReadback>();
    if (reader == null) {
      throw StateError(
        '${wearable.name}: SD configuration readback is unavailable.',
      );
    }
    final actual = await _retryOnTimeout(reader.readSensorConfigurations);
    final selected = <SensorConfiguration, SensorConfigurationValue>{};
    for (final entry in actual.entries) {
      final intended = selections[wearable.deviceId]
          ?.entries
          .where(
            (choice) => _sensorId(choice.key) == _sensorId(entry.key),
          )
          .firstOrNull;
      final value = intended?.value ?? entry.value;
      if (value is! SensorConfigurationOpenEarableV2Value ||
          value.frequencyHz <= 0 ||
          !(value.recordData || value.streamData)) {
        continue;
      }
      final recording = value.copyWith(
        options: {
          ...value.options,
          const RecordSensorConfigOption(),
        },
      );
      if (!entry.key.values.contains(recording)) {
        throw StateError(
          '${wearable.name}: ${entry.key.name} cannot record to SD at the selected rate.',
        );
      }
      selected[entry.key] = recording;
    }
    if (selected.isEmpty) {
      throw StateError(
        '${wearable.name}: enable the required sensors in Configure and apply their sampling rates before recording.',
      );
    }
    String? side;
    try {
      side = (await wearable
              .getCapability<StereoDevice>()
              ?.position
              .timeout(const Duration(seconds: 2)))
          ?.name;
    } catch (_) {/* A missing side is kept unknown. */}
    final suffix = '${side ?? 'ear'}_${ordinal}_';
    final prefix = '${_safeTag(sessionTag, 63 - suffix.length)}$suffix';
    final device = _SdDevice(wearable, reader, selected, prefix, side);
    final toDisable = _withoutSd(actual);
    await reader.applySensorConfigurations(toDisable);
    if (toDisable.isNotEmpty) {
      await Future<void>.delayed(settleDuration);
    }
    final manager = wearable.requireCapability<EdgeRecorderManager>();
    await _retryOnTimeout(
      () => manager.setFilePrefix(prefix).timeout(const Duration(seconds: 5)),
    );
    final confirmedPrefix = await _retryOnTimeout(
      () => manager.filePrefix.timeout(const Duration(seconds: 5)),
    );
    if (confirmedPrefix != prefix) {
      throw StateError(
        '${wearable.name}: SD filename prefix was not accepted.',
      );
    }
    device.prefixConfirmed = true;
    device.status = 'prepared';
    return device;
  }

  Future<T> _retryOnTimeout<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on TimeoutException {
      if (settleDuration > Duration.zero) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return action();
    }
  }

  Future<void> start() async {
    await Future.wait(_devices.values.map(_startDevice));
  }

  Future<void> _startDevice(_SdDevice device) async {
    device.status = 'start_requested';
    device.startRequested = true; // A failed write may still reach the device.
    onEvent('earable_sd_start_requested', device.metadata, device.id);
    await device.reader.applySensorConfigurations(device.selected);
    await Future<void>.delayed(settleDuration);
    if (!device.connected) {
      throw StateError(
        '${device.wearable.name}: Bluetooth disconnected during SD start; recording state is unknown.',
      );
    }
    device.status = 'recording_configuration_confirmed';
    onEvent('earable_sd_configuration_confirmed', device.metadata, device.id);
  }

  void disconnected(String id) {
    final device = _devices[id];
    if (device == null) return;
    device.connected = false;
    device.status = 'disconnected_sd_state_unknown';
    onEvent('earable_sd_disconnected', device.metadata, id);
  }

  /// Reconnect never resets the clock, changes the prefix, or starts a new file.
  Future<void> reattach(Wearable wearable) async {
    final device = _devices[wearable.deviceId];
    if (device == null) {
      throw StateError(
        'Connect ${wearable.name} before starting a new session.',
      );
    }
    device.wearable = wearable;
    device.reader = wearable.requireCapability<SensorConfigurationReadback>();
    device.connected = true;
    device.status = 'reconnected_sd_state_unconfirmed';
    final prefix = await wearable
        .requireCapability<EdgeRecorderManager>()
        .filePrefix
        .timeout(const Duration(seconds: 5));
    final actual = await device.reader.readSensorConfigurations();
    final matched = prefix == device.prefix &&
        device.selected.entries.every(
          (expected) => actual.entries.any(
            (entry) =>
                _sensorId(entry.key) == _sensorId(expected.key) &&
                entry.value == expected.value,
          ),
        );
    if (!matched) {
      onEvent('earable_sd_reconnect_mismatch', device.metadata, device.id);
      throw StateError(
        '${wearable.name}: SD settings changed while disconnected. Stop and start a new session.',
      );
    }
    device.status = 'recording_configuration_confirmed_after_reconnect';
    onEvent('earable_sd_reconnected', device.metadata, device.id);
  }

  /// Always attempts both ears. The caller saves warnings in the phone session.
  Future<List<String>> stop() async {
    final results = await Future.wait(_devices.values.map(_stopDevice));
    return [
      for (final error in results)
        if (error != null) error,
    ];
  }

  Future<String?> _stopDevice(_SdDevice device) async {
    if (!device.startRequested) return null;
    try {
      if (!device.connected) {
        throw StateError(
          'Bluetooth is disconnected; SD may still be recording.',
        );
      }
      final manager =
          device.wearable.requireCapability<EdgeRecorderManager>();
      if (await manager.filePrefix.timeout(const Duration(seconds: 5)) !=
          device.prefix) {
        throw StateError(
          'SD filename prefix changed; stop the earbud manually.',
        );
      }
      onEvent('earable_sd_stop_requested', device.metadata, device.id);
      final actual = await device.reader.readSensorConfigurations();
      await device.reader.applySensorConfigurations(
        _withoutSd(
          actual,
          forceIds:
              device.selected.keys.map(_sensorId).whereType<int>().toSet(),
        ),
      );
      await Future<void>.delayed(settleDuration);
      if (!device.connected) {
        throw StateError(
          'Bluetooth disconnected before SD stop was confirmed.',
        );
      }
      device.status = 'stopped_configuration_confirmed';
      device.startRequested = false;
      onEvent('earable_sd_stopped', device.metadata, device.id);
      return null;
    } catch (error) {
      device.status = 'stop_unconfirmed';
      device.error = error.toString();
      onEvent('earable_sd_stop_unconfirmed', device.metadata, device.id);
      return '${device.wearable.name}: SD stop unconfirmed. $error';
    }
  }

  static Map<SensorConfiguration, SensorConfigurationValue> _withoutSd(
    Map<SensorConfiguration, SensorConfigurationValue> values, {
    Set<int> forceIds = const {},
  }) =>
      {
        for (final entry in values.entries)
          if (entry.value is SensorConfigurationOpenEarableV2Value &&
              ((entry.value as SensorConfigurationOpenEarableV2Value)
                      .recordData ||
                  forceIds.contains(_sensorId(entry.key))))
            entry.key:
                (entry.value as SensorConfigurationOpenEarableV2Value).copyWith(
              options: (entry.value as SensorConfigurationOpenEarableV2Value)
                  .options
                  .where((option) => option is! RecordSensorConfigOption)
                  .toSet(),
            ),
      };

  static int? _sensorId(SensorConfiguration configuration) =>
      configuration is SensorConfigurationOpenEarableV2
          ? configuration.sensorId
          : null;

  static String _safeTag(String raw, int maxLength) {
    final safe = raw.replaceAll(RegExp('[^A-Za-z0-9_-]'), '_');
    return safe.length > maxLength ? safe.substring(0, maxLength) : safe;
  }
}

class _SdDevice {
  _SdDevice(this.wearable, this.reader, this.selected, this.prefix, this.side);
  Wearable wearable;
  SensorConfigurationReadback reader;
  final Map<SensorConfiguration, SensorConfigurationValue> selected;
  final String prefix;
  final String? side;
  bool connected = true;
  bool prefixConfirmed = false;
  bool startRequested = false;
  String status = 'preparing';
  String? error;
  String get id => wearable.deviceId;

  Map<String, Object?> get metadata => {
        'device_id': id,
        'device_name': wearable.name,
        'side': side,
        'storage': 'earbud_sd',
        'filename_prefix': prefix,
        'filename_pattern': '$prefix*.oe',
        'prefix_confirmed': prefixConfirmed,
        'status': status,
        'bluetooth_connected': connected,
        'file_write_verified': false,
        'files_embedded_in_phone_export': false,
        'ble_usage': 'live_preview_and_clock_measurements_only',
        'clock_domain': 'earbud_micros_with_offset',
        'timing_events': 'research_observations.csv',
        'sd_audio_timestamp_semantics':
            'Firmware block timestamp; not a phone receipt timestamp. Preserve raw timestamps when importing.',
        'sensors': [
          for (final entry in selected.entries)
            {
              'sensor_id': EarableSdSession._sensorId(entry.key),
              'name': entry.key.name,
              'sample_rate_hz':
                  (entry.value as SensorFrequencyConfigurationValue)
                      .frequencyHz,
              'stream_preview':
                  (entry.value as SensorConfigurationOpenEarableV2Value)
                      .streamData,
            },
        ],
        if (error != null) 'error': error,
      };
}
