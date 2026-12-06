import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:universal_ble/universal_ble.dart';

import '../../open_earable_flutter.dart';

/// A class that establishes and manages Bluetooth Low Energy (BLE)
/// communication with OpenEarable devices.
class BleManager extends BleGattManager {
  static const int _desiredMtu = 60;
  static const Duration _defaultReadTimeout = Duration(seconds: 4);
  int _mtu = _desiredMtu; // Largest Byte package sent is 42 bytes for IMU
  int get mtu => _mtu;

  final Map<String, StreamController<List<int>>> _streamControllers = {};
  final Map<String, Future<void>> _subscriptionSetups = {};
  final Map<String, Future<void>> _subscriptionTeardowns = {};

  /// A stream of discovered devices during scanning.
  StreamController<DiscoveredDevice>? _scanStreamController;

  Stream<DiscoveredDevice> get scanStream => _scanStreamController!.stream;

  String _getCharacteristicKey(String deviceId, String characteristicId) =>
      "$deviceId||$characteristicId";

  final Map<String, Completer<(bool, List<BleService>)>> _connectionCompleters =
      {};
  final Map<String, Future<(bool, List<BleService>)>> _connectionFutures = {};
  final Map<String, VoidCallback> _connectCallbacks = {};
  final Map<String, VoidCallback> _disconnectCallbacks = {};
  final Map<String, String?> _lastDisconnectReasons = {};

  final List<String> _connectedDevicesIds = [];
  StreamSubscription<AvailabilityState>? _availabilitySubscription;
  final Map<String, Future<void>> _adapterShutdowns = {};

  bool _firstScan = true;
  bool _isScanning = false;

  final Duration connectionTimeout;

  BleManager({this.connectionTimeout = const Duration(seconds: 30)}) {
    _init();
  }

  @override
  bool isConnected(String deviceId) {
    return _connectedDevicesIds.contains(deviceId);
  }

  void _closeAndRemoveStreamsForDevice(String deviceId) {
    final prefix = "$deviceId||";
    final keys =
        _streamControllers.keys.where((key) => key.startsWith(prefix)).toList();

    for (final key in keys) {
      logger.d("Closing stream for $key due to device disconnection");
      _streamControllers.remove(key)?.close();
      _subscriptionSetups.remove(key);
      _subscriptionTeardowns.remove(key);
    }
  }

  void _init() {
    _scanStreamController = StreamController<DiscoveredDevice>.broadcast(
      onCancel: _handleScanListenersCancelled,
    );

    _availabilitySubscription = UniversalBle.availabilityStream.listen((state) {
      if (state == AvailabilityState.poweredOff) {
        // Adapter shutdown does not always emit a disconnect for each device.
        for (final deviceId in {
          ..._connectedDevicesIds,
          ..._disconnectCallbacks.keys,
        }) {
          _handleDisconnect(deviceId, 'Bluetooth adapter powered off');
          // Android may retain a GATT handle tied to the stopped BT service.
          _adapterShutdowns[deviceId] ??=
              UniversalBle.disconnect(deviceId).catchError((Object error) {
            logger.w('Bluetooth shutdown cleanup failed for $deviceId: $error');
          }).whenComplete(() {
            _adapterShutdowns.remove(deviceId);
          });
        }
      }
    });

    UniversalBle.onConnectionChange = (
      String deviceId,
      bool isConnected,
      String? error,
    ) {
      // Keep the reason visible: without it a mid-recording drop cannot be
      // told apart from an intentional disconnect after the fact.
      logger.d(
        "Connection change for $deviceId: $isConnected"
        "${error != null ? ' (reason: $error)' : ''}",
      );
      if (isConnected) {
        _connectedDevicesIds.add(deviceId);
        _connectCallbacks[deviceId]?.call();
        _connectCallbacks.remove(deviceId);
      } else {
        _handleDisconnect(deviceId, error);
      }
    };

    UniversalBle.onValueChange = (
      String deviceId,
      String characteristicId,
      Uint8List value,
      int? timestamp,
    ) {
      String streamIdentifier =
          _getCharacteristicKey(deviceId, characteristicId);
      if (!_streamControllers.containsKey(streamIdentifier)) {
        return;
      }
      if (_streamControllers[streamIdentifier] == null) {
        logger.w("Stream controller for $streamIdentifier is null");
        return;
      }
      _streamControllers[streamIdentifier]!.add(value);
    };
  }

  /// Platform-reported reason of the most recent link loss for [deviceId]
  /// (null if none was reported). Set before disconnect callbacks run, so
  /// listeners can read it to learn why the device dropped.
  String? lastDisconnectReason(String deviceId) =>
      _lastDisconnectReasons[deviceId];

  void _handleDisconnect(String deviceId, [String? error]) {
    _lastDisconnectReasons[deviceId] = error;
    _connectedDevicesIds.removeWhere((id) => id == deviceId);
    _closeAndRemoveStreamsForDevice(deviceId);
    _disconnectCallbacks.remove(deviceId)?.call();
  }

  static Future<bool> checkAndRequestPermissions() async {
    bool permGranted = false;

    // Don't run `Platform.is*` on web
    if (!kIsWeb && Platform.isAndroid) {
      Map<Permission, PermissionStatus> statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.location,
      ].request();

      permGranted = (statuses[Permission.bluetoothScan]!.isGranted &&
          statuses[Permission.bluetoothConnect]!.isGranted &&
          statuses[Permission.location]!.isGranted);
    } else {
      permGranted = true;
    }

    return permGranted;
  }

  static Future<bool> checkPermissions() async {
    if (kIsWeb) {
      return true; // Permissions are not required on web
    }

    return await Permission.bluetoothScan.isGranted &&
        await Permission.bluetoothConnect.isGranted &&
        await Permission.location.isGranted;
  }

  /// Initiates the BLE device scan to discover nearby Bluetooth devices.
  Future<void> startScan({
    bool checkAndRequestPermissions = true,
    Set<String> webOptionalServiceUuids = const {},
  }) async {
    bool? permGranted;

    if (checkAndRequestPermissions) {
      permGranted = await BleManager.checkAndRequestPermissions();
    }

    if (permGranted == true || !checkAndRequestPermissions) {
      // Workaround for iOS, otherwise we need to press the scan button twice for it
      for (int i = 0;
          i < ((!kIsWeb && Platform.isIOS && _firstScan) ? 2 : 1);
          ++i) {
        if (i == 1) {
          await Future.delayed(const Duration(seconds: 1));
        }

        await UniversalBle.stopScan();

        UniversalBle.onScanResult = (bleDevice) {
          _scanStreamController?.add(
            DiscoveredDevice(
              id: bleDevice.deviceId,
              name: bleDevice.name ?? "",
              manufacturerData:
                  bleDevice.manufacturerDataList.firstOrNull?.toUint8List() ??
                      Uint8List.fromList([]),
              rssi: bleDevice.rssi ?? -1,
              serviceUuids: bleDevice.services,
            ),
          );
        };

        if (!kIsWeb) {
          List<DiscoveredDevice> devices = await getSystemDevices();
          for (var device in devices) {
            _scanStreamController?.add(device);
          }
        }
        _isScanning = true;
        try {
          await UniversalBle.startScan(
            platformConfig: kIsWeb
                ? PlatformConfig(
                    web: WebOptions(
                      optionalServices:
                          webOptionalServiceUuids.toList(growable: false),
                    ),
                  )
                : null,
          );
        } catch (_) {
          _isScanning = false;
          rethrow;
        }
      }
      _firstScan = false;
    }
  }

  /// Stops the underlying BLE scan once no scan listeners remain, or immediately
  /// when [force] is true.
  Future<void> stopScan({bool force = false}) async {
    if (!force && (_scanStreamController?.hasListener ?? false)) {
      return;
    }
    if (!_isScanning && !force) {
      return;
    }
    _isScanning = false;
    try {
      await UniversalBle.stopScan();
    } catch (error) {
      logger.w("Failed to stop BLE scan: $error");
    }
  }

  void _handleScanListenersCancelled() {
    if (_isScanning) {
      unawaited(stopScan());
    }
  }

  /// Retrieves a list of system devices.
  /// Throws an exception if called on web.
  /// If no devices are found, returns an empty list.
  /// If the platform is not web, it uses `UniversalBle.getSystemDevices`.
  Future<List<DiscoveredDevice>> getSystemDevices({
    bool checkAndRequestPermissions = true,
  }) async {
    if (checkAndRequestPermissions &&
        !await BleManager.checkAndRequestPermissions()) {
      throw Exception("Permissions not granted");
    }
    if (kIsWeb) {
      throw Exception("getSystemDevices is not supported on web");
    }
    return UniversalBle.getSystemDevices().then((devices) {
      return devices.map((device) {
        return DiscoveredDevice(
          id: device.deviceId,
          name: device.name ?? "",
          manufacturerData:
              device.manufacturerDataList.firstOrNull?.toUint8List() ??
                  Uint8List.fromList([]),
          rssi: device.rssi ?? -1,
          serviceUuids: device.services,
        );
      }).toList();
    });
  }

  /// Connects to the specified Earable device.
  ///
  /// When [onDisconnect] fires, [lastDisconnectReason] holds the
  /// platform-reported reason of the link loss, if any.
  Future<(bool, List<BleService>)> connectToDevice(
    DiscoveredDevice device,
    VoidCallback onDisconnect,
  ) async {
    await _adapterShutdowns[device.id];
    final pendingConnection = _connectionFutures[device.id];
    if (pendingConnection != null) {
      logger.d("Reusing pending connection for ${device.id}");
      return pendingConnection;
    }

    // Multi-device setup: only reset stale streams for the device that is
    // being connected, not globally for all devices.
    _closeAndRemoveStreamsForDevice(device.id);

    final completer = Completer<(bool, List<BleService>)>();
    _connectionCompleters[device.id] = completer;
    late final Timer connectionDeadline;
    late final Future<(bool, List<BleService>)> connectionFuture;
    connectionFuture = completer.future.whenComplete(() {
      connectionDeadline.cancel();
      if (identical(_connectionFutures[device.id], connectionFuture)) {
        _connectionFutures.remove(device.id);
      }
    });
    _connectionFutures[device.id] = connectionFuture;

    void failConnection(Object error, StackTrace stack) {
      if (!identical(_connectionCompleters[device.id], completer)) return;
      logger
          .e('BLE connection failed for ${device.name} (${device.id}): $error');
      _connectCallbacks.remove(device.id);
      _disconnectCallbacks.remove(device.id);
      _connectionCompleters.remove(device.id);
      _connectedDevicesIds.removeWhere((id) => id == device.id);
      _closeAndRemoveStreamsForDevice(device.id);

      // Cancel a pending native connection, and make a retry wait for cleanup.
      // A Dart Future timeout alone does not cancel CoreBluetooth's request.
      late final Future<void> cleanup;
      cleanup = UniversalBle.disconnect(
        device.id,
        timeout: const Duration(seconds: 5),
      ).timeout(const Duration(seconds: 5)).catchError((Object cleanupError) {
        logger
            .w('BLE connection cleanup failed for ${device.id}: $cleanupError');
      }).whenComplete(() {
        if (identical(_adapterShutdowns[device.id], cleanup)) {
          _adapterShutdowns.remove(device.id);
        }
      });
      _adapterShutdowns[device.id] = cleanup;
      if (!completer.isCompleted) completer.completeError(error, stack);
    }

    connectionDeadline = Timer(connectionTimeout, () {
      failConnection(
        TimeoutException(
            'BLE connection or service discovery timed out', connectionTimeout),
        StackTrace.current,
      );
    });
    logger.i('BLE connecting to ${device.name} (${device.id})');

    _connectCallbacks[device.id] = () async {
      try {
        logger.i('BLE link established for ${device.id}; preparing services');
        if (!kIsWeb && !Platform.isLinux) {
          _mtu = await UniversalBle.requestMtu(device.id, _desiredMtu);
        }

        final services = await UniversalBle.discoverServices(device.id);
        logger.i('BLE discovered ${services.length} services for ${device.id}');

        if (!completer.isCompleted) {
          completer.complete((true, services));
        }
      } catch (error, stack) {
        failConnection(error, stack);
      } finally {
        if (identical(_connectionCompleters[device.id], completer)) {
          _connectionCompleters.remove(device.id);
          _connectCallbacks.remove(device.id);
        }
      }
    };

    _disconnectCallbacks[device.id] = () {
      _connectionCompleters[device.id]?.complete((false, <BleService>[]));
      _connectionCompleters.remove(device.id);
      _connectCallbacks.remove(device.id);
      _connectionFutures.remove(device.id);

      onDisconnect();
    };

    unawaited(
      UniversalBle.connect(
        device.id,
        timeout: connectionTimeout,
        platformConfig: ConnectionPlatformConfig(
          // A new Flutter engine cannot receive the old GATT client's callbacks.
          android: AndroidConnectionOptions(closeGattOnDetach: true),
        ),
      ).catchError((Object error, StackTrace stack) {
        failConnection(error, stack);
      }),
    );

    return connectionFuture;
  }

  /// Checks if the connected device has a specific service.
  @override
  Future<bool> hasService({
    required String deviceId,
    required String serviceId,
  }) async {
    if (!isConnected(deviceId)) {
      throw Exception("Device is not connected");
    }

    List<BleService> services = await UniversalBle.discoverServices(deviceId);
    for (final service in services) {
      if (service.uuid.toLowerCase() == serviceId.toLowerCase()) {
        return true;
      }
    }
    return false;
  }

  /// Checks if the connected device has a specific characteristic.
  @override
  Future<bool> hasCharacteristic({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    if (!isConnected(deviceId)) {
      throw Exception("Device is not connected");
    }
    List<BleService> services = await UniversalBle.discoverServices(deviceId);
    for (final service in services) {
      if (service.uuid.toLowerCase() == serviceId.toLowerCase()) {
        for (final characteristic in service.characteristics) {
          if (characteristic.uuid.toLowerCase() ==
              characteristicId.toLowerCase()) {
            return true;
          }
        }
      }
    }
    return false;
  }

  /// Writes byte data to a specific characteristic of the connected Earable device.
  @override
  Future<void> write({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
    required List<int> byteData,
    bool withoutResponse = false,
  }) async {
    if (!isConnected(deviceId)) {
      throw Exception("Write failed because no Earable is connected");
    }
    await UniversalBle.write(
      deviceId,
      serviceId,
      characteristicId,
      Uint8List.fromList(byteData),
      withoutResponse: withoutResponse,
    );
  }

  /// Subscribes to a specific characteristic of the connected Earable device.
  @override
  Future<Stream<List<int>>> subscribe({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    logger.d(
      "Subscribing to $deviceId, service $serviceId, characteristic $characteristicId",
    );
    String streamIdentifier = _getCharacteristicKey(
      deviceId,
      characteristicId,
    );
    final pendingTeardown = _subscriptionTeardowns[streamIdentifier];
    if (pendingTeardown != null) {
      try {
        await pendingTeardown;
      } catch (error) {
        logger.w(
          "Previous unsubscribe for $streamIdentifier failed before resubscribe: $error",
        );
      } finally {
        if (identical(
          _subscriptionTeardowns[streamIdentifier],
          pendingTeardown,
        )) {
          _subscriptionTeardowns.remove(streamIdentifier);
        }
      }
    }

    StreamController<List<int>>? streamController =
        _streamControllers[streamIdentifier];
    streamController ??= StreamController<List<int>>.broadcast();
    _streamControllers[streamIdentifier] = streamController;

    _subscriptionSetups[streamIdentifier] ??=
        UniversalBle.subscribeNotifications(
      deviceId,
      serviceId,
      characteristicId,
    );

    try {
      await _subscriptionSetups[streamIdentifier];
    } catch (_) {
      _subscriptionSetups.remove(streamIdentifier);
      _streamControllers.remove(streamIdentifier);
      await streamController.close();
      rethrow;
    }

    streamController.onCancel = () async {
      // A canceled controller may finish closing after a replacement
      // subscription has already installed a new controller for the same
      // characteristic. Only the controller that still owns the map entry may
      // tear down the native notification subscription.
      if (identical(
        _streamControllers[streamIdentifier],
        streamController,
      )) {
        final canceledController = _streamControllers.remove(streamIdentifier);
        _subscriptionSetups.remove(streamIdentifier);
        if (canceledController != null && !canceledController.isClosed) {
          unawaited(canceledController.close());
        }

        final teardown = UniversalBle.unsubscribe(
          deviceId,
          serviceId,
          characteristicId,
        );
        _subscriptionTeardowns[streamIdentifier] = teardown;

        try {
          await teardown;
        } catch (error) {
          logger.w("Unsubscribe failed for $streamIdentifier: $error");
        } finally {
          if (identical(_subscriptionTeardowns[streamIdentifier], teardown)) {
            _subscriptionTeardowns.remove(streamIdentifier);
          }
        }
      }
    };

    return streamController.stream;
  }

  /// Reads data from a specific characteristic of the connected Earable device.
  @override
  Future<List<int>> read({
    required String deviceId,
    required String serviceId,
    required String characteristicId,
  }) async {
    if (!isConnected(deviceId)) {
      throw Exception("Read failed because no Earable is connected");
    }

    final response = await UniversalBle.read(
      deviceId,
      serviceId,
      characteristicId,
      timeout: _defaultReadTimeout,
    );
    return response.toList();
  }

  @override
  Future<void> disconnect(String deviceId) {
    return UniversalBle.disconnect(deviceId);
  }

  /// Cancel connection state subscription
  void dispose() {
    _availabilitySubscription?.cancel();
    UniversalBle.onConnectionChange = (
      String deviceId,
      bool isConnected,
      String? error,
    ) {};
    _isScanning = false;
    UniversalBle.stopScan();
    UniversalBle.onScanResult = (_) {};
    _scanStreamController?.close();

    for (var controller in _streamControllers.values) {
      controller.close();
    }
  }
}
