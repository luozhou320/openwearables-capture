import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/wearable_display_group.dart';

class _Stereo implements StereoDevice {
  _Stereo({required this.positionValue});

  final DevicePosition? positionValue;

  @override
  Future<DevicePosition?> get position async => positionValue;

  @override
  Future<StereoDevice?> get pairedDevice async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Firmware implements DeviceFirmwareVersion {
  _Firmware(this.read);

  final Future<String?> Function() read;

  @override
  Future<String?> readDeviceFirmwareVersion() => read();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Wearable extends Wearable {
  _Wearable({
    required this.id,
    required _Stereo stereo,
    _Firmware? firmware,
  }) : super(
          name: 'OpenEarable-0AD3',
          disconnectNotifier: WearableDisconnectNotifier(),
        ) {
    registerCapability<StereoDevice>(stereo);
    if (firmware != null) {
      registerCapability<DeviceFirmwareVersion>(firmware);
    }
  }

  final String id;

  @override
  String get deviceId => id;

  @override
  Future<void> disconnect() async {}
}

void main() {
  group('buildWearableDisplayGroups firmware gate', () {
    Future<List<WearableDisplayGroup>> groups(
      _Wearable left,
      _Wearable right,
    ) =>
        buildWearableDisplayGroups(
          [left, right],
          shouldCombinePair: (a, b) => true,
        );

    _Wearable ear(
      String id,
      DevicePosition position, {
      _Firmware? firmware,
    }) =>
        _Wearable(
          id: id,
          stereo: _Stereo(positionValue: position),
          firmware: firmware,
        );

    test('unreadable firmware versions do not split the pair', () async {
      // A transient BLE timeout/error must not permanently separate the
      // stereo pair into two single rows.
      final left = ear(
        'L',
        DevicePosition.left,
        firmware: _Firmware(() => throw StateError('Disconnected')),
      );
      final right = ear(
        'R',
        DevicePosition.right,
        firmware: _Firmware(() async => '2.3.5'),
      );

      final result = await groups(left, right);
      expect(result, hasLength(1));
      expect(result.single.isCombined, isTrue);
    });

    test('both-unreadable firmware versions stay combined', () async {
      final left = ear(
        'L',
        DevicePosition.left,
        firmware: _Firmware(() async => null),
      );
      final right = ear(
        'R',
        DevicePosition.right,
        firmware: _Firmware(() async => null),
      );

      final result = await groups(left, right);
      expect(result, hasLength(1));
      expect(result.single.isCombined, isTrue);
    });

    test('a genuine firmware mismatch splits the pair', () async {
      final left = ear(
        'L',
        DevicePosition.left,
        firmware: _Firmware(() async => '2.3.3'),
      );
      final right = ear(
        'R',
        DevicePosition.right,
        firmware: _Firmware(() async => '2.3.5'),
      );

      final result = await groups(left, right);
      expect(result, hasLength(2));
      expect(result.every((group) => !group.isCombined), isTrue);
    });

    test('matching firmware versions combine', () async {
      final left = ear(
        'L',
        DevicePosition.left,
        firmware: _Firmware(() async => '2.3.5'),
      );
      final right = ear(
        'R',
        DevicePosition.right,
        firmware: _Firmware(() async => 'v2.3.5'),
      );

      final result = await groups(left, right);
      expect(result, hasLength(1));
      expect(result.single.isCombined, isTrue);
    });
  });
}
