import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:open_earable_flutter/src/constants.dart';
import 'package:open_earable_flutter/src/models/devices/bluetooth_wearable.dart';
import 'package:pub_semver/pub_semver.dart';

import '../../../open_earable_flutter.dart' hide Version;
import '../../managers/v2_sensor_handler.dart';
import '../capabilities/device_firmware_version.dart';
import 'battery_gatt_reader/battery_energy_status_gatt_reader.dart';
import 'battery_gatt_reader/battery_health_status_gatt_reader.dart';
import 'battery_gatt_reader/battery_level_status_gatt_reader.dart';
import 'battery_gatt_reader/battery_level_status_service_gatt_reader.dart';

const String _ledSetColorCharacteristic =
    "81040e7a-4819-11ee-be56-0242ac120002";
const String _ledSetStateCharacteristic =
    "81040e7b-4819-11ee-be56-0242ac120002";

const String _deviceIdentifierCharacteristicUuid =
    "45622511-6468-465a-b141-0b9b0f96b468";
const String _deviceFirmwareVersionCharacteristicUuid =
    "45622513-6468-465a-b141-0b9b0f96b468";
const String _deviceHardwareVersionCharacteristicUuid =
    "45622512-6468-465a-b141-0b9b0f96b468";

const String _audioConfigServiceUuid = "1410df95-5f68-4ebb-a7c7-5e0fb9ae7557";
const String _micSelectCharacteristicUuid =
    "0x1410df97-5f68-4ebb-a7c7-5e0fb9ae7557";
const String _audioModeCharacteristicUuid =
    "0x1410df96-5f68-4ebb-a7c7-5e0fb9ae7557";
const String _buttonServiceUuid = "29c10bdc-4773-11ee-be56-0242ac120002";
const String _buttonCharacteristicUuid = "29c10f38-4773-11ee-be56-0242ac120002";

const String timeSynchronizationServiceUuid =
    "2e04cbf7-939d-4be5-823e-271838b75259";
const String _timeSyncTimeMappingCharacteristicUuid =
    "2e04cbf8-939d-4be5-823e-271838b75259";
const String _timeSyncRttCharacteristicUuid =
    "2e04cbf9-939d-4be5-823e-271838b75259";

final VersionConstraint _versionConstraint =
    VersionConstraint.parse(">=2.1.0 <2.4.0");

List<V2SensorConfig> _decodeConfigurationSnapshot(
  List<int> data, {
  Set<int>? expectedSensorIds,
}) {
  if (data.isEmpty ||
      data.length % 3 != 0 ||
      data.any((byte) => byte < 0 || byte > 255)) {
    throw const FormatException('Invalid sensor configuration response.');
  }
  final seen = <int>{};
  for (var offset = 0; offset < data.length; offset += 3) {
    if (!seen.add(data[offset]) || (data[offset + 2] & ~0x03) != 0) {
      throw const FormatException('Ambiguous sensor configuration response.');
    }
  }
  if (expectedSensorIds != null &&
      (seen.length != expectedSensorIds.length ||
          !seen.containsAll(expectedSensorIds))) {
    throw const FormatException(
      'Incomplete or unknown sensor configuration response.',
    );
  }
  return V2SensorConfig.listFromBytes(Uint8List.fromList(data));
}

// MARK: OpenEarableV2

/// Represents the OpenEarable V2 device.
/// This class implements various interfaces to provide functionality
/// such as sensor management, LED control, battery status, and device information.
/// It extends the Wearable class and implements several interfaces
/// to provide a comprehensive set of features for the OpenEarable V2 device.
/// The class is designed to be used with the OpenEarable Flutter SDK.
/// It provides methods to read and write data to the device,
/// manage sensors, control LEDs, and retrieve battery and device information.
/// The class also provides streams for monitoring battery and power status,
/// as well as health and energy status.
class OpenEarableV2 extends BluetoothWearable
    with
        DeviceFirmwareVersionNumberExt,
        BatteryLevelStatusGattReader,
        BatteryLevelStatusServiceGattReader,
        BatteryHealthStatusGattReader,
        BatteryEnergyStatusGattReader
    implements
        SensorManager,
        SensorConfigurationManager,
        SensorConfigurationReadback,
        RgbLed,
        StatusLed,
        BatteryEnergyStatusService,
        DeviceIdentifier,
        DeviceFirmwareVersion,
        DeviceHardwareVersion,
        MicrophoneManager<OpenEarableV2Mic>,
        AudioModeManager,
        EdgeRecorderManager,
        ButtonManager,
        StereoDevice,
        SystemDevice {
  static const String deviceInfoServiceUuid =
      "45622510-6468-465a-b141-0b9b0f96b468";
  static const String ledServiceUuid = "81040a2e-4819-11ee-be56-0242ac120002";
  static const String batteryServiceUuid = "180F";
  static const Set<String> serviceUuids = {
    sensorServiceUuid,
    parseInfoServiceUuid,
    deviceInfoServiceUuid,
    ledServiceUuid,
    batteryServiceUuid,
    _buttonServiceUuid,
    _audioConfigServiceUuid,
  };

  final List<Sensor> _sensors;
  final List<SensorConfiguration> _sensorConfigurations;
  Future<void> _configurationWriteTail = Future<void>.value();
  Future<void>? _pendingConfigurationWrite;

  final bool _isConnectedViaSystem;
  @override
  bool get isConnectedViaSystem => _isConnectedViaSystem;

  @override
  Stream<Map<SensorConfiguration, SensorConfigurationValue>>
      get sensorConfigurationStream {
    StreamController<Map<SensorConfiguration, SensorConfigurationValue>>
        controller =
        StreamController<Map<SensorConfiguration, SensorConfigurationValue>>();

    controller.onCancel = () {
      _sensorConfigSubscription?.cancel();
      _sensorConfigSubscription = null;
    };

    controller.onListen = () async {
      _sensorConfigSubscription?.cancel();

      try {
        final configStream = await bleManager.subscribe(
          deviceId: deviceId,
          serviceId: sensorServiceUuid,
          characteristicId: sensorConfigStateCharacteristicUuid,
        );
        if (controller.isClosed) {
          return;
        }
        _sensorConfigSubscription = configStream.listen(
          (data) {
            if (!controller.isClosed) {
              controller.add(_parseConfigMap(data));
            }
          },
          onError: (error) {
            logger.e('Error in sensor configuration stream: $error');
            if (!controller.isClosed) {
              controller.addError(error);
            }
          },
        );
      } catch (error, stack) {
        logger.e('Error setting up sensor configuration stream: $error');
        if (!controller.isClosed) {
          controller.addError(error, stack);
        }
      }

      try {
        final data = await bleManager.read(
          deviceId: deviceId,
          serviceId: sensorServiceUuid,
          characteristicId: sensorConfigStateCharacteristicUuid,
        );
        if (!controller.isClosed) {
          controller.add(_parseConfigMap(data));
        }
      } catch (error, stack) {
        logger.e('Error reading initial sensor configuration: $error');
        if (!controller.isClosed) {
          controller.addError(error, stack);
        }
      }
    };
    return controller.stream;
  }

  Map<SensorConfiguration, SensorConfigurationValue> _parseConfigMap(
    List<int> data, {
    bool strict = false,
  }) {
    final sensorConfigs = strict
        ? _decodeConfigurationSnapshot(
            data,
            expectedSensorIds: {
              for (final config in _sensorConfigurations)
                if (config is SensorConfigurationOpenEarableV2) config.sensorId,
            },
          )
        : V2SensorConfig.listFromBytes(Uint8List.fromList(data));
    logger.d('Received sensor configuration data: $sensorConfigs');

    Map<SensorConfiguration, SensorConfigurationValue> sensorConfigMap = {};

    for (V2SensorConfig sensorConfig in sensorConfigs) {
      // Find the matching sensor configuration
      SensorConfiguration? matchingConfig = _sensorConfigurations.where(
        (config) {
          if (config is SensorConfigurationOpenEarableV2) {
            return config.sensorId == sensorConfig.sensorId;
          }
          return false;
        },
      ).firstOrNull;

      if (matchingConfig == null) {
        if (strict) {
          throw FormatException('Unknown sensor ID ${sensorConfig.sensorId}.');
        }
        logger.w(
          'No matching sensor configuration found for ID: ${sensorConfig.sensorId}',
        );
        continue;
      }

      SensorConfigurationValue? sensorConfigValue = matchingConfig.values.where(
        (value) {
          if (value is SensorConfigurationOpenEarableV2Value) {
            return value.frequencyIndex == sensorConfig.sampleRateIndex &&
                value.streamData == sensorConfig.streamData &&
                value.recordData == sensorConfig.storeData;
          }
          return false;
        },
      ).firstOrNull;

      if (sensorConfigValue == null) {
        if (strict) {
          throw FormatException(
            'Unsupported actual configuration for sensor ${sensorConfig.sensorId}.',
          );
        }
        logger.w(
          'No matching sensor configuration value found for sensor ID: ${sensorConfig.sensorId}',
        );
        continue;
      }
      sensorConfigMap[matchingConfig] = sensorConfigValue;
    }

    return sensorConfigMap;
  }

  @override
  Future<Map<SensorConfiguration, SensorConfigurationValue>>
      readSensorConfigurations({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
    if (!bleManager.isConnected(deviceId)) {
      throw StateError('Device is disconnected.');
    }
    final data = await bleManager
        .read(
          deviceId: deviceId,
          serviceId: sensorServiceUuid,
          characteristicId: sensorConfigStateCharacteristicUuid,
        )
        .timeout(timeout);
    return Map.unmodifiable(_parseConfigMap(data, strict: true));
  }

  @override
  Future<Map<SensorConfiguration, SensorConfigurationValue>>
      applySensorConfigurations(
    Map<SensorConfiguration, SensorConfigurationValue> requested, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
    final target = <SensorConfiguration, SensorConfigurationValue>{};
    final packets = <List<int>>[];
    // Validate the whole request before submitting any side effects. Identity
    // matters: similarly named configurations can belong to different ears.
    for (final entry in requested.entries) {
      final config = entry.key;
      final value = entry.value;
      if (config is! SensorConfigurationOpenEarableV2 ||
          !_sensorConfigurations.any((item) => identical(item, config)) ||
          value is! SensorConfigurationOpenEarableV2Value ||
          !config.values.any((item) => item == value)) {
        throw ArgumentError('Unsupported configuration for this device.');
      }
      final snapshot = value.copyWith(options: Set.unmodifiable(value.options));
      target[config] = snapshot;
      packets.add(
        V2SensorConfig(
          sensorId: config.sensorId,
          sampleRateIndex: snapshot.frequencyIndex,
          streamData: snapshot.streamData,
          storeData: snapshot.recordData,
        ).toBytes(),
      );
    }
    final operation = _configurationWriteTail.then((_) async {
      final clock = Stopwatch()..start();
      Duration remaining() {
        final left = timeout - clock.elapsed;
        if (left <= Duration.zero) {
          throw TimeoutException(
            'Sensor configuration readback timed out.',
            timeout,
          );
        }
        return left;
      }

      // Future.timeout cannot cancel a native GATT write. A previous call may
      // have timed out while that write can still enable SD later. Do not let
      // a retry, stop, or even an empty readback request overtake it.
      if (_pendingConfigurationWrite case final pending?) {
        await pending
            .then<void>((_) {}, onError: (Object _, StackTrace __) {})
            .timeout(
              remaining(),
              onTimeout: () => throw TimeoutException(
                'A previous sensor configuration write is still pending; '
                'device configuration is not yet settled.',
                timeout,
              ),
            );
      }
      for (final packet in packets) {
        if (!bleManager.isConnected(deviceId)) {
          throw StateError('Device is disconnected.');
        }
        final write = bleManager.write(
          deviceId: deviceId,
          serviceId: sensorServiceUuid,
          characteristicId: sensorConfigurationV2CharacteristicUuid,
          byteData: packet,
        );
        _pendingConfigurationWrite = write;
        void settled() {
          if (identical(_pendingConfigurationWrite, write)) {
            _pendingConfigurationWrite = null;
          }
        }

        unawaited(
          write.then<void>(
            (_) => settled(),
            onError: (Object _, StackTrace __) => settled(),
          ),
        );
        await write.timeout(remaining());
      }
      while (true) {
        final actual = await readSensorConfigurations(timeout: remaining());
        if (target.entries.every((entry) => actual[entry.key] == entry.value)) {
          return actual;
        }
        final left = remaining();
        await Future<void>.delayed(
          left < const Duration(milliseconds: 100)
              ? left
              : const Duration(milliseconds: 100),
        );
      }
    });
    _configurationWriteTail =
        operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  StreamSubscription? _sensorConfigSubscription;
  StreamSubscription? _buttonSubscription;

  @override
  final Set<OpenEarableV2Mic> availableMicrophones;
  @override
  final Set<AudioMode> availableAudioModes;

  @override
  Future<String> get filePrefix async {
    List<int> prefixBytes = await bleManager.read(
      deviceId: deviceId,
      serviceId: sensorServiceUuid,
      characteristicId: sensorEdgeRecorderFilePrefixCharacteristicUuid,
    );
    return String.fromCharCodes(prefixBytes);
  }

  @override
  Stream<ButtonEvent> get buttonEvents {
    StreamController<ButtonEvent> controller = StreamController<ButtonEvent>();

    controller.onCancel = () {
      _buttonSubscription?.cancel();
      _buttonSubscription = null;
    };

    controller.onListen = () async {
      _buttonSubscription?.cancel();

      try {
        final buttonStream = await bleManager.subscribe(
          deviceId: deviceId,
          serviceId: _buttonServiceUuid,
          characteristicId: _buttonCharacteristicUuid,
        );
        if (controller.isClosed) {
          return;
        }
        _buttonSubscription = buttonStream.listen(
          (data) {
            if (!controller.isClosed && data.isNotEmpty) {
              int buttonState = data[0];
              if (buttonState == 0) {
                controller.add(ButtonEvent.released);
              } else if (buttonState == 1) {
                controller.add(ButtonEvent.pressed);
              }
            }
          },
          onError: (error) {
            logger.e('Error in button events stream: $error');
            if (!controller.isClosed) {
              controller.addError(error);
            }
          },
        );
      } catch (error, stack) {
        logger.e('Error setting up button events stream: $error');
        if (!controller.isClosed) {
          controller.addError(error, stack);
        }
      }

      try {
        final data = await bleManager.read(
          deviceId: deviceId,
          serviceId: _buttonServiceUuid,
          characteristicId: _buttonCharacteristicUuid,
        );
        if (!controller.isClosed && data.isNotEmpty) {
          int buttonState = data[0];
          if (buttonState == 0) {
            controller.add(ButtonEvent.released);
          } else if (buttonState == 1) {
            controller.add(ButtonEvent.pressed);
          }
        }
      } catch (error, stack) {
        logger.e('Error reading initial button state: $error');
        if (!controller.isClosed) {
          controller.addError(error, stack);
        }
      }
    };

    return controller.stream;
  }

  OpenEarableV2({
    required super.name,
    required super.disconnectNotifier,
    required List<Sensor> sensors,
    required List<SensorConfiguration> sensorConfigurations,
    required super.bleManager,
    required super.discoveredDevice,
    this.availableMicrophones = const {},
    this.availableAudioModes = const {},
    bool isConnectedViaSystem = false,
  })  : _sensors = sensors,
        _sensorConfigurations = sensorConfigurations,
        _isConnectedViaSystem = isConnectedViaSystem;

  @override
  String get deviceId => discoveredDevice.id;

  @override
  String? getWearableIconPath({
    bool darkmode = false,
    WearableIconVariant variant = WearableIconVariant.single,
  }) {
    String basePath =
        'packages/open_earable_flutter/assets/wearable_icons/open_earable_v2';

    if (!darkmode) {
      switch (variant) {
        case WearableIconVariant.left:
          return '$basePath/left.png';
        case WearableIconVariant.right:
          return '$basePath/right.png';
        case WearableIconVariant.pair:
          return '$basePath/pair.png';
        case WearableIconVariant.single:
          break;
      }
    }

    if (darkmode) {
      return '$basePath/icon_no_text_white.svg';
    }

    return '$basePath/icon_no_text.svg';
  }

  @override
  Future<void> writeLedColor({
    required int r,
    required int g,
    required int b,
  }) async {
    if (r < 0 || r > 255 || g < 0 || g > 255 || b < 0 || b > 255) {
      throw ArgumentError('The color values must be in range 0-255');
    }
    ByteData data = ByteData(3);
    data.setUint8(0, r);
    data.setUint8(1, g);
    data.setUint8(2, b);
    await bleManager.write(
      deviceId: discoveredDevice.id,
      serviceId: ledServiceUuid,
      characteristicId: _ledSetColorCharacteristic,
      byteData: data.buffer.asUint8List(),
    );
  }

  @override
  Future<void> showStatus(bool status) async {
    ByteData statusData = ByteData(1);
    statusData.setUint8(0, status ? 0 : 1);
    await bleManager.write(
      deviceId: discoveredDevice.id,
      serviceId: ledServiceUuid,
      characteristicId: _ledSetStateCharacteristic,
      byteData: statusData.buffer.asUint8List(),
    );
  }

  // MARK: DeviceIdentifier / DeviceFirmwareVersion / DeviceHardwareVersion

  /// Reads the device identifier from the connected OpenEarable device.
  ///
  /// Returns a `Future` that completes with the device identifier as a `String`.
  @override
  Future<String?> readDeviceIdentifier() async {
    List<int> deviceIdentifierBytes = await bleManager.read(
      deviceId: discoveredDevice.id,
      serviceId: deviceInfoServiceUuid,
      characteristicId: _deviceIdentifierCharacteristicUuid,
    );
    int nullIndex = deviceIdentifierBytes.indexOf(0);
    if (nullIndex != -1) {
      deviceIdentifierBytes = deviceIdentifierBytes.sublist(0, nullIndex);
    }
    return String.fromCharCodes(deviceIdentifierBytes);
  }

  /// Reads the device firmware version from the connected OpenEarable device.
  ///
  /// Returns a `Future` that completes with the device firmware version as a `String`.
  @override
  Future<String?> readDeviceFirmwareVersion() async {
    List<int> deviceGenerationBytes = await bleManager.read(
      deviceId: discoveredDevice.id,
      serviceId: deviceInfoServiceUuid,
      characteristicId: _deviceFirmwareVersionCharacteristicUuid,
    );
    int nullIndex = deviceGenerationBytes.indexOf(0);
    if (nullIndex != -1) {
      deviceGenerationBytes = deviceGenerationBytes.sublist(0, nullIndex);
    }
    return String.fromCharCodes(deviceGenerationBytes);
  }

  @override
  VersionConstraint get supportedFirmwareRange => _versionConstraint;

  /// Reads the device hardware version from the connected OpenEarable device.
  ///
  /// Returns a `Future` that completes with the device firmware version as a `String`.
  @override
  Future<String?> readDeviceHardwareVersion() async {
    List<int> hardwareGenerationBytes = await bleManager.read(
      deviceId: discoveredDevice.id,
      serviceId: deviceInfoServiceUuid,
      characteristicId: _deviceHardwareVersionCharacteristicUuid,
    );
    int nullIndex = hardwareGenerationBytes.indexOf(0);
    if (nullIndex != -1) {
      hardwareGenerationBytes = hardwareGenerationBytes.sublist(0, nullIndex);
    }
    return String.fromCharCodes(hardwareGenerationBytes);
  }

  // MARK: SensorManager / SensorConfigurationManager

  @override
  Future<void> disconnect() {
    return bleManager.disconnect(discoveredDevice.id);
  }

  @override
  List<SensorConfiguration> get sensorConfigurations =>
      List.unmodifiable(_sensorConfigurations);

  @override
  List<Sensor> get sensors => List.unmodifiable(_sensors);

  // MARK: MicrophoneManager

  @override
  Future<void> setMicrophone(OpenEarableV2Mic microphone) {
    if (!availableMicrophones.contains(microphone)) {
      throw ArgumentError('Microphone not available: ${microphone.key}');
    }

    return bleManager.write(
      deviceId: deviceId,
      serviceId: _audioConfigServiceUuid,
      characteristicId: _micSelectCharacteristicUuid,
      byteData: [microphone.id],
    );
  }

  @override
  Future<OpenEarableV2Mic> getMicrophone() async {
    List<int> microphoneBytes = await bleManager.read(
      deviceId: deviceId,
      serviceId: _audioConfigServiceUuid,
      characteristicId: _micSelectCharacteristicUuid,
    );

    if (microphoneBytes.length != 1) {
      throw StateError(
        'Microphone characteristic expected 1 value, but got ${microphoneBytes.length}',
      );
    }

    int microphoneId = microphoneBytes[0];
    return availableMicrophones.firstWhere((mic) => mic.id == microphoneId);
  }

  // MARK: AudioModeManager

  @override
  void setAudioMode(AudioMode audioMode) {
    if (!availableAudioModes.contains(audioMode)) {
      throw ArgumentError('Audio mode not available: ${audioMode.key}');
    }

    bleManager.write(
      deviceId: deviceId,
      serviceId: _audioConfigServiceUuid,
      characteristicId: _audioModeCharacteristicUuid,
      byteData: [audioMode.id],
    );
  }

  @override
  Future<AudioMode> getAudioMode() async {
    List<int> audioModeBytes = await bleManager.read(
      deviceId: deviceId,
      serviceId: _audioConfigServiceUuid,
      characteristicId: _audioModeCharacteristicUuid,
    );

    if (audioModeBytes.length != 1) {
      throw StateError(
        'Audio mode characteristic expected 1 value, but got ${audioModeBytes.length}',
      );
    }

    int audioModeId = audioModeBytes[0];
    return availableAudioModes.firstWhere((mode) => mode.id == audioModeId);
  }

  // MARK: EdgeRecorderManager

  @override
  Future<void> setFilePrefix(String prefix) {
    return bleManager.write(
      deviceId: deviceId,
      serviceId: sensorServiceUuid,
      characteristicId: sensorEdgeRecorderFilePrefixCharacteristicUuid,
      byteData: prefix.codeUnits,
    );
  }

  // MARK: StereoDevice

  @override
  Future<DevicePosition?> get position async {
    List<int> positionBytes;
    try {
      positionBytes = await bleManager.read(
        deviceId: deviceId,
        serviceId: "1410df95-5f68-4ebb-a7c7-5e0fb9ae7557",
        characteristicId: "1410df98-5f68-4ebb-a7c7-5e0fb9ae7557",
      );
    } catch (e) {
      logger.w("Failed to read position characteristic: $e");
      return _determinePositionFromName(name);
    }

    if (positionBytes.length != 1) {
      logger.e("Expected 1 byte for position, but got ${positionBytes.length}");
      return null;
    }

    return switch (positionBytes[0]) {
      0 => DevicePosition.left,
      1 => DevicePosition.right,
      _ => null,
    };
  }

  DevicePosition? _determinePositionFromName(String name) {
    if (name.endsWith('-L')) {
      return DevicePosition.left;
    } else if (name.endsWith('-R')) {
      return DevicePosition.right;
    }
    return null;
  }

  StereoDevice? _pairedDevice;

  @override
  Future<StereoDevice?> get pairedDevice async {
    return _pairedDevice;
  }

  @override
  Future<void> pair(StereoDevice device) async {
    if (device == await pairedDevice) return;
    _pairedDevice = device;
    _pairedDevice!.pair(this);
  }

  @override
  Future<void> unpair() async {
    if (await pairedDevice == null) return;
    _pairedDevice?.unpair();
    _pairedDevice = null;
  }
}

// MARK: OpenEarableV2Mic

class OpenEarableV2Mic extends Microphone {
  final int id;

  const OpenEarableV2Mic({
    required this.id,
    required super.key,
  });
}

class OpenEarableV2PairingRule extends PairingRule<OpenEarableV2> {
  @override
  Future<bool> isValidPair(OpenEarableV2 left, OpenEarableV2 right) async {
    // Example rule: both devices must be OpenEarable V2 and have different positions
    DevicePosition? leftPosition = await left.position;
    DevicePosition? rightPosition = await right.position;
    if (leftPosition == null || rightPosition == null) {
      return false;
    }
    if (leftPosition == rightPosition) {
      return false;
    }

    return left.name == right.name;
  }
}

// MARK: PowerSavingModeManager

/// OpenEarable V2 implementation of [PowerSavingModeManager].
class OpenEarableV2PowerSavingManager implements PowerSavingModeManager {
  /// Creates a manager that talks to the OpenEarable V2 power saving service.
  OpenEarableV2PowerSavingManager({
    required this.bleManager,
    required this.deviceId,
  });

  /// GATT manager used for BLE communication.
  final BleGattManager bleManager;

  /// Connected wearable id.
  final String deviceId;

  List<PowerSavingMode>? _supportedModesCache;

  @override
  Future<List<PowerSavingMode>> readSupportedPowerSavingModes() async {
    final cachedModes = _supportedModesCache;
    if (cachedModes != null) {
      return cachedModes;
    }

    final bytes = await bleManager.read(
      deviceId: deviceId,
      serviceId: powerSavingServiceUuid,
      characteristicId: powerSavingSupportedModesCharacteristicUuid,
    );

    final modes = _decodeSupportedModes(bytes);
    _supportedModesCache = modes;
    return modes;
  }

  @override
  Future<PowerSavingMode> readPowerSavingMode() async {
    final modeBytes = await bleManager.read(
      deviceId: deviceId,
      serviceId: powerSavingServiceUuid,
      characteristicId: powerSavingModeCharacteristicUuid,
    );

    if (modeBytes.length != 1) {
      throw StateError(
        'Power saving mode characteristic expected 1 value, but got ${modeBytes.length}',
      );
    }

    final modeId = modeBytes[0];
    final supportedModes = await readSupportedPowerSavingModes();
    for (final mode in supportedModes) {
      if (mode.id == modeId) {
        return mode;
      }
    }

    throw StateError(
      'Current power saving mode $modeId is not advertised as supported',
    );
  }

  @override
  Future<void> setPowerSavingMode(PowerSavingMode mode) {
    if (mode.id < 0 || mode.id > 0xFF) {
      throw RangeError.range(mode.id, 0, 0xFF, 'mode.id');
    }

    return bleManager.write(
      deviceId: deviceId,
      serviceId: powerSavingServiceUuid,
      characteristicId: powerSavingModeCharacteristicUuid,
      byteData: [mode.id],
    );
  }

  List<PowerSavingMode> _decodeSupportedModes(List<int> bytes) {
    if (bytes.isEmpty) {
      throw StateError(
        'Supported power saving modes characteristic is too short: ${bytes.length}',
      );
    }

    final modeCount = bytes[0];
    var offset = 1;
    final modes = <PowerSavingMode>[];

    for (var i = 0; i < modeCount; i++) {
      if (offset + 2 > bytes.length) {
        throw StateError(
          'Supported power saving modes ended before mode header $i',
        );
      }

      final modeId = bytes[offset++];
      final nameLength = bytes[offset++];

      if (offset + nameLength > bytes.length) {
        throw StateError(
          'Supported power saving mode $modeId has an incomplete name',
        );
      }

      final name = utf8.decode(bytes.sublist(offset, offset + nameLength));
      offset += nameLength;

      modes.add(PowerSavingMode(id: modeId, name: name));
    }

    return List.unmodifiable(modes);
  }
}

// MARK: OpenEarable Sync Time packet

enum _TimeSyncOperation {
  request(0x00),
  response(0x01);

  final int value;
  const _TimeSyncOperation(this.value);
}

class _SyncTimePacket {
  final int version;
  final _TimeSyncOperation op;
  final int seq;
  final int timePhoneSend;
  final int timeDeviceReceive;
  final int timeDeviceSend;

  factory _SyncTimePacket.fromBytes(Uint8List bytes) {
    if (bytes.length != 28) {
      throw ArgumentError.value(
        bytes,
        'bytes',
        'SyncTimePacket must contain exactly 28 bytes',
      );
    }

    ByteData bd = ByteData.sublistView(bytes);
    int version = bd.getUint8(0);
    _TimeSyncOperation op =
        _TimeSyncOperation.values.firstWhere((e) => e.value == bd.getUint8(1));
    int seq = bd.getUint16(2, Endian.little);
    int timePhoneSend = bd.getUint64(4, Endian.little);
    int timeDeviceReceive = bd.getUint64(12, Endian.little);
    int timeDeviceSend = bd.getUint64(20, Endian.little);

    return _SyncTimePacket(
      version: version,
      op: op,
      seq: seq,
      timePhoneSend: timePhoneSend,
      timeDeviceReceive: timeDeviceReceive,
      timeDeviceSend: timeDeviceSend,
    );
  }

  const _SyncTimePacket({
    required this.version,
    required this.op,
    required this.seq,
    required this.timePhoneSend,
    required this.timeDeviceReceive,
    required this.timeDeviceSend,
  });

  /// Serialize packet to bytes.
  /// Layout (little-endian):
  /// [0]    : version (1 byte)
  /// [1]    : operation (1 byte)
  /// [2..3] : sequence (uint16)
  /// [4..11]: timePhoneSend (uint64)
  /// [12..19]: timeDeviceReceive (uint64)
  /// [20..27]: timeDeviceSend (uint64)
  Uint8List toBytes() {
    if (seq < 0 || seq > 0xFFFF) {
      throw ArgumentError.value(seq, 'seq', 'Must fit in two bytes (0..65535)');
    }

    final ByteData bd = ByteData(28);
    bd.setUint8(0, version);
    bd.setUint8(1, op.value);
    bd.setUint16(2, seq, Endian.little);
    bd.setUint64(4, timePhoneSend, Endian.little);
    bd.setUint64(12, timeDeviceReceive, Endian.little);
    bd.setUint64(20, timeDeviceSend, Endian.little);
    return bd.buffer.asUint8List();
  }

  @override
  String toString() {
    return '_SyncTimePacket(version: $version, op: $op, seq: $seq, timePhoneSend: $timePhoneSend, timeDeviceReceive: $timeDeviceReceive, timeDeviceSend: $timeDeviceSend)';
  }
}

// MARK: TimeSynchronizable

class OpenEarableV2TimeSyncImp
    implements TimeSynchronizable, TimeSyncDiagnostics {
  final BleGattManager bleManager;
  final String deviceId;
  final Duration operationTimeout;
  final Duration sampleInterval;
  final int Function() _unixNowUs;
  final Set<int>? _expectedSensorIds;

  OpenEarableV2TimeSyncImp({
    required this.bleManager,
    required this.deviceId,
    this.operationTimeout = const Duration(seconds: 8),
    this.sampleInterval = const Duration(milliseconds: 50),
    int Function()? unixNowUs,
    Set<int>? expectedSensorIds,
  })  : _unixNowUs = unixNowUs ?? _readUnixUs,
        _expectedSensorIds = expectedSensorIds == null
            ? null
            : Set.unmodifiable(expectedSensorIds);

  static int _readUnixUs() => DateTime.now().microsecondsSinceEpoch;
  static const int _timeSyncSampleCount = 7;
  bool _synchronized = false;
  bool _writesAllowed = true;
  int _generation = 0;
  int _nextSequence = 0;
  Future<void> _operationTail = Future<void>.value();
  Future<void>? _syncRequest;
  Future<void>? _pendingClockWrite;
  _TimeSyncRun? _activeRun;
  TimeSyncMeasurement? _lastMeasurement;

  @override
  bool get isTimeSynchronized =>
      _synchronized && bleManager.isConnected(deviceId);

  @override
  bool get timeSyncWritesAllowed => _writesAllowed;

  @override
  TimeSyncMeasurement? get lastTimeSyncMeasurement => _lastMeasurement;

  /// Called by the wearable's disconnect listener. This connection's last
  /// successful offset write cannot establish the next connection's state.
  void resetTimeSynchronization() {
    _synchronized = false;
    _lastMeasurement = null;
    _generation++;
    _activeRun
        ?.fail(StateError('Device disconnected during time measurement.'));
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final generation = _generation;
    final result = _operationTail.then((_) {
      if (generation != _generation) {
        throw StateError('Time synchronization was cancelled.');
      }
      return operation();
    });
    _operationTail =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  @override
  Future<void> synchronizeTime() {
    if (!_writesAllowed) {
      return Future<void>.error(
        StateError('Device clock writes are disabled.'),
      );
    }
    if (_syncRequest case final pending?) return pending;
    late final Future<void> pending;
    pending = _enqueue(() async {
      if (!_writesAllowed) {
        throw StateError('Device clock writes are disabled.');
      }
      await _measure(writeOffset: true);
    }).whenComplete(() {
      if (identical(_syncRequest, pending)) _syncRequest = null;
    });
    _syncRequest = pending;
    return pending;
  }

  @override
  Future<TimeSyncMeasurement> measureTimeOffset() =>
      _enqueue(() => _measure(writeOffset: false));

  @override
  Future<void> setTimeSyncWritesAllowed(bool allowed) async {
    _writesAllowed = allowed;
    if (!allowed) await cancelTimeSynchronization();
  }

  @override
  Future<void> cancelTimeSynchronization() async {
    _generation++;
    _activeRun?.fail(StateError('Time synchronization was cancelled.'));
    await _operationTail;
    // A timeout on a GATT write cannot cancel the native operation. Waiting
    // here prevents capture from starting while such a write is outstanding.
    if (_pendingClockWrite case final pending?) {
      await pending.timeout(operationTimeout);
    }
  }

  /// SD files outlive BLE connections. Read the current device state instead
  /// of relying only on this app process's recording lock.
  Future<bool> _sdRecordingIsActive(_TimeSyncRun run) async {
    try {
      final data = await run.wait(
        bleManager.read(
          deviceId: deviceId,
          serviceId: sensorServiceUuid,
          characteristicId: sensorConfigStateCharacteristicUuid,
        ),
      );
      return _decodeConfigurationSnapshot(
        data,
        expectedSensorIds: _expectedSensorIds,
      ).any((config) => config.storeData);
    } catch (error) {
      throw StateError(
        'Cannot verify SD recording state; device clock update refused: $error',
      );
    }
  }

  Future<TimeSyncMeasurement> _measure({required bool writeOffset}) async {
    final startedUnixUs = _unixNowUs();
    final run = _TimeSyncRun(operationTimeout);
    final generation = _generation;
    _activeRun = run;
    final samples = <TimeSyncSample>[];
    StreamSubscription<List<int>>? subscription;
    Completer<TimeSyncSample>? response;
    _SyncTimePacket? request;
    int requestMonotonicUs = 0;
    int? firstSendUnixUs;
    int? firstSendMonotonicUs;
    TimeSyncSample? selected;
    int? appliedOffsetUs;
    bool writeSubmitted = false;
    bool writeOutcomeUnknown = false;
    bool offsetApplied = false;
    String? clockWriteSkippedReason;

    TimeSyncMeasurement result({required bool success, Object? error}) {
      return TimeSyncMeasurement(
        deviceId: deviceId,
        startedUnixUs: startedUnixUs,
        completedUnixUs: _unixNowUs(),
        probeOnly: !writeOffset || clockWriteSkippedReason != null,
        success: success,
        offsetApplied: offsetApplied,
        samples: samples,
        selectedSample: selected,
        appliedOffsetUs: appliedOffsetUs,
        error: error?.toString(),
        clockWriteOutcomeUnknown: writeOutcomeUnknown,
        clockWriteSkippedReason: clockWriteSkippedReason,
      );
    }

    try {
      if (kIsWeb) {
        throw UnsupportedError(
          'OpenEarable clock measurements require native Uint64 support.',
        );
      }
      if (!bleManager.isConnected(deviceId)) {
        throw StateError('Device is disconnected.');
      }
      if (_pendingClockWrite != null) {
        throw StateError(
          'A previous clock write is still pending. Reconnect before capture.',
        );
      }
      final streamFuture = bleManager
          .subscribe(
        deviceId: deviceId,
        serviceId: timeSynchronizationServiceUuid,
        characteristicId: _timeSyncRttCharacteristicUuid,
      )
          .then((stream) async {
        if (run.finished) {
          // Release a notification stream whose native setup finished after
          // the operation timed out or was cancelled.
          await stream.listen((_) {}).cancel();
        }
        return stream;
      });
      final stream = await run.wait(streamFuture);
      subscription = stream.listen(
        (bytes) {
          if (run.finished) return;
          final t4MonotonicUs = run.clock.elapsedMicroseconds;
          final t4UnixUs = _unixNowUs();
          try {
            final packet = _SyncTimePacket.fromBytes(Uint8List.fromList(bytes));
            if (packet.version != 1) {
              throw const FormatException('Unsupported time packet version.');
            }
            final sent = request;
            if (packet.op != _TimeSyncOperation.response ||
                sent == null ||
                packet.seq != sent.seq ||
                packet.timePhoneSend != sent.timePhoneSend ||
                response == null ||
                response.isCompleted) {
              return;
            }
            final sample = TimeSyncSample(
              sequence: packet.seq,
              phoneSendUnixUs: sent.timePhoneSend,
              deviceReceiveUs: packet.timeDeviceReceive,
              deviceSendUs: packet.timeDeviceSend,
              phoneReceiveUnixUs: t4UnixUs,
              phoneSendMonotonicUs: requestMonotonicUs,
              phoneReceiveMonotonicUs: t4MonotonicUs,
            );
            if (sample.deviceProcessingUs < 0 ||
                sample.transportRoundTripUs < 0) {
              throw const FormatException('Invalid time packet ordering.');
            }
            final elapsedWallUs = t4UnixUs - firstSendUnixUs!;
            final elapsedMonotonicUs = t4MonotonicUs - firstSendMonotonicUs!;
            if (sample.phoneWallClockChangeUs.abs() > 5000 ||
                (elapsedWallUs - elapsedMonotonicUs).abs() > 5000) {
              throw StateError(
                'Phone wall clock changed during time measurement.',
              );
            }
            response.complete(sample);
          } catch (error) {
            run.fail(error);
          }
        },
        onError: run.fail,
        onDone: () {
          run.fail(StateError('Time notification stream closed.'));
        },
      );

      for (var index = 0; index < _timeSyncSampleCount; index++) {
        run.check();
        response = Completer<TimeSyncSample>();
        requestMonotonicUs = run.clock.elapsedMicroseconds;
        request = _SyncTimePacket(
          version: 1,
          op: _TimeSyncOperation.request,
          seq: _nextSequence++ & 0xffff,
          timePhoneSend: _unixNowUs(),
          timeDeviceReceive: 0,
          timeDeviceSend: 0,
        );
        firstSendUnixUs ??= request.timePhoneSend;
        firstSendMonotonicUs ??= requestMonotonicUs;
        await run.wait(
          bleManager.write(
            deviceId: deviceId,
            serviceId: timeSynchronizationServiceUuid,
            characteristicId: _timeSyncRttCharacteristicUuid,
            byteData: request.toBytes(),
          ),
        );
        samples.add(await run.wait(response.future));
        if (index + 1 < _timeSyncSampleCount) {
          await run.wait(Future<void>.delayed(sampleInterval));
        }
      }
      selected = samples.reduce(
        (best, item) =>
            item.transportRoundTripUs < best.transportRoundTripUs ? item : best,
      );
      if (writeOffset) {
        run.check();
        // This protocol has no atomic check-and-set. Callers must serialize
        // SD start/configuration commands with synchronization as well.
        final sdActive = await _sdRecordingIsActive(run);
        run.check();
        if (!_writesAllowed || generation != _generation) {
          throw StateError('Device clock writes are disabled.');
        }
        if (sdActive) {
          // The already collected RTT samples remain useful. Do not rewrite
          // an ongoing file's clock or claim a new connection was synchronized.
          clockWriteSkippedReason = 'sd_recording_active';
          final measurement = result(success: true);
          if (generation == _generation) _lastMeasurement = measurement;
          return measurement;
        }
        final offset = selected.phoneMinusDeviceOffsetUs.round();
        final data = ByteData(8)..setInt64(0, offset, Endian.little);
        _synchronized = false;
        writeSubmitted = true;
        final write = bleManager.write(
          deviceId: deviceId,
          serviceId: timeSynchronizationServiceUuid,
          characteristicId: _timeSyncTimeMappingCharacteristicUuid,
          byteData: data.buffer.asUint8List(),
        );
        _pendingClockWrite = write;
        unawaited(
          write.then<void>(
            (_) {
              if (identical(_pendingClockWrite, write)) {
                _pendingClockWrite = null;
              }
            },
            onError: (Object _, StackTrace __) {
              if (identical(_pendingClockWrite, write)) {
                _pendingClockWrite = null;
              }
            },
          ),
        );
        await run.wait(write);
        offsetApplied = true;
        appliedOffsetUs = offset;
        _synchronized =
            generation == _generation && bleManager.isConnected(deviceId);
      }
      final measurement = result(success: true);
      if (generation == _generation) _lastMeasurement = measurement;
      return measurement;
    } catch (error) {
      writeOutcomeUnknown = writeSubmitted && !offsetApplied;
      if (writeSubmitted) _synchronized = false;
      final measurement = result(success: false, error: error);
      if (generation == _generation) _lastMeasurement = measurement;
      rethrow;
    } finally {
      run.finished = true;
      try {
        await subscription?.cancel().timeout(operationTimeout);
      } finally {
        if (identical(_activeRun, run)) _activeRun = null;
      }
    }
  }
}

class _TimeSyncRun {
  _TimeSyncRun(this.timeout);
  final Duration timeout;
  final Stopwatch clock = Stopwatch()..start();
  final Completer<void> cancelled = Completer<void>();
  Object? failure;
  bool finished = false;

  void fail(Object error) {
    failure ??= error;
    if (!cancelled.isCompleted) cancelled.complete();
  }

  void check() {
    if (failure case final error?) throw error;
    if (clock.elapsed >= timeout) {
      throw TimeoutException('Time measurement timed out.', timeout);
    }
  }

  Future<T> wait<T>(Future<T> operation) async {
    // A native operation may already have been submitted when cancellation
    // wins. Observe its later failure even when check() throws immediately.
    unawaited(
      operation.then<void>((_) {}, onError: (Object _, StackTrace __) {}),
    );
    check();
    try {
      return await Future.any<T>([
        operation,
        cancelled.future.then<T>((_) => throw failure!),
      ]).timeout(timeout - clock.elapsed);
    } on TimeoutException catch (error) {
      fail(error);
      rethrow;
    }
  }
}
