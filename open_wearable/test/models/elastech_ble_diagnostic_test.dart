import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/elastech_frame_decoder.dart';

void main() {
  group('ElasTechFrameDecoder', () {
    test('handles split, coalesced, and noisy BLE notifications', () {
      final decoder = ElasTechFrameDecoder();
      expect(decoder.decode([0x00, 0xfa, 0x01]), isEmpty);
      expect(
        decoder.decode([0x02, 0x03, 0xaa, 0xfa, 0x04, 0x05, 0x06, 0xaa]),
        [
          [0xfa, 0x01, 0x02, 0x03, 0xaa],
          [0xfa, 0x04, 0x05, 0x06, 0xaa],
        ],
      );
    });
  });

  group('ElasTechBleDiagnosticController', () {
    test('retains native timestamps, raw bytes, and reconstructed frames', () {
      final controller = ElasTechBleDiagnosticController();
      controller.acceptEvent({
        'event': 'connecting',
        'connection_segment': 1,
        'device': 'AA:BB:CC:DD:EE:FF',
      });
      controller.acceptEvent({
        'event': 'notification_ready',
        'connection_segment': 1,
        'ok': true,
      });
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 1,
        'notification_index': 1,
        'host_monotonic_ns': 1000,
        'host_unix_ns': 2000,
        'raw_hex': 'fa01',
      });
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 1,
        'notification_index': 2,
        'host_monotonic_ns': 3000,
        'host_unix_ns': 4000,
        'raw_hex': '0203aafa040506aa',
      });

      final notification = controller.lastNotification!;
      expect(
        notification.rawBytes,
        [0x02, 0x03, 0xaa, 0xfa, 0x04, 0x05, 0x06, 0xaa],
      );
      expect(notification.frames, [
        [0xfa, 0x01, 0x02, 0x03, 0xaa],
        [0xfa, 0x04, 0x05, 0x06, 0xaa],
      ]);
      expect(notification.framesInNotification, 2);
      expect(notification.hostMonotonicNs, 3000);
      expect(notification.hostUnixNs, 4000);
      expect(notification.indexIsHardwareSequence, isFalse);
      expect(notification.sampleTimeKnown, isFalse);
      expect(controller.notificationsReceived, 2);
      expect(controller.framesReceived, 2);
    });

    test('drops stale events and does not carry partial frames across segments',
        () {
      final controller = ElasTechBleDiagnosticController();
      controller.acceptEvent({
        'event': 'connecting',
        'connection_segment': 2,
      });
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 2,
        'notification_index': 1,
        'host_monotonic_ns': 1000,
        'host_unix_ns': 2000,
        'raw_hex': 'fa01',
      });
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 1,
        'notification_index': 9,
        'host_monotonic_ns': 500,
        'host_unix_ns': 500,
        'raw_hex': '0203aa',
      });
      expect(controller.framesReceived, 0);
      expect(controller.notificationsReceived, 1);

      controller.acceptEvent({
        'event': 'connecting',
        'connection_segment': 3,
      });
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 3,
        'notification_index': 1,
        'host_monotonic_ns': 3000,
        'host_unix_ns': 4000,
        'raw_hex': '0203aa',
      });
      expect(controller.framesReceived, 0);
      expect(controller.notificationsReceived, 1);
    });

    test('emits the original notification with every reconstructed frame',
        () async {
      final controller = ElasTechBleDiagnosticController();
      final received = <ElasTechBleNotification>[];
      final subscription = controller.notificationStream.listen(received.add);
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 4,
        'notification_index': 8,
        'host_monotonic_ns': 1000,
        'host_unix_ns': 2000,
        'raw_hex': 'fa010203aafa040506aa',
      });

      expect(received, hasLength(1));
      expect(received.single.frames, hasLength(2));
      expect(received.single.rawBytes, hasLength(10));
      expect(received.single.connectionSegment, 4);
      expect(received.single.notificationIndex, 8);
      await subscription.cancel();
      controller.dispose();
    });

    test('failed fixed-name connection returns to a retryable state', () {
      final controller = ElasTechBleDiagnosticController()
        ..connecting = true
        ..acceptEvent({
          'event': 'connect_failed',
          'message': 'Smart-H was not found',
        });
      expect(controller.connecting, isFalse);
      expect(controller.connected, isFalse);
      expect(controller.error, 'Smart-H was not found');
      controller.dispose();
    });

    test('counts malformed raw notifications without inventing samples', () {
      final controller = ElasTechBleDiagnosticController();
      controller.acceptEvent({
        'event': 'notification',
        'connection_segment': 0,
        'notification_index': 1,
        'host_monotonic_ns': 1000,
        'host_unix_ns': 2000,
        'raw_hex': 'abc',
      });
      expect(controller.malformedNotifications, 1);
      expect(controller.framesReceived, 0);
      expect(controller.lastNotification, isNull);
    });
  });
}
