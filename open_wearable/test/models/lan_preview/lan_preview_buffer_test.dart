import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/lan_preview/lan_preview_buffer.dart';

void main() {
  ElasTechBleNotification notification(int index) => ElasTechBleNotification(
        notificationIndex: index,
        connectionSegment: 7,
        hostMonotonicNs: 90071992547409930 + index,
        hostUnixNs: 1700000000000000000 + index,
        rawBytes: const [0xfa, 0x12, 0x34, 0x1e, 0xaa],
        frames: const [
          [0xfa, 0x12, 0x34, 0x1e, 0xaa],
          [0xfa, 0x01, 0x02, 0x1f, 0xaa],
        ],
      );

  test('ElasTech preserves frame position, segment and exact source times', () {
    final buffer = LanPreviewBuffer();
    buffer.acceptElasTech(notification(11));

    final samples = buffer.takeElasTech();
    expect(samples, hasLength(2));
    expect(samples[0], {
      'raw': 0x1234,
      'rate': 30,
      'notification_index': 11,
      'frame_index': 0,
      'connection_segment': 7,
      'host_monotonic_ns': '90071992547409941',
      'host_unix_ns': '1700000000000000011',
      'device_timestamp_ns': null,
    });
    expect(samples[1]['frame_index'], 1);
    expect(buffer.takeElasTech(), isEmpty);
  });

  test('Polar forwards only valid samples without losing int64 timestamps', () {
    final buffer = LanPreviewBuffer();
    buffer.acceptPolar({
      'event': 'hr',
      'connection_segment': 3,
      'host_monotonic_ns': 1000000001,
      'host_unix_ns': 1700000000000000001,
      'samples': [
        {
          'bpm': 72,
          'rr_ms': [801, 815],
          'contact': true,
          'contact_supported': true,
        },
      ],
    });
    buffer.acceptPolar({
      'event': 'ecg',
      'connection_segment': 3,
      'stream_run_id': 4,
      'host_monotonic_ns': 1000000002,
      'host_unix_ns': 1700000000000000002,
      'samples': [
        {'timestamp_ns': 9007199254740993, 'uv': 12.5},
        {'timestamp_ns': 'not-an-int', 'uv': 99},
        {'timestamp_ns': 9007199254740994, 'uv': double.nan},
      ],
    });
    buffer.acceptPolar({
      'event': 'acc',
      'connection_segment': 3,
      'stream_run_id': 4,
      'host_monotonic_ns': 1000000003,
      'host_unix_ns': 1700000000000000003,
      'samples': [
        {
          'timestamp_ns': 9007199254740995,
          'x_mg': 1,
          'y_mg': -2.5,
          'z_mg': 980,
        },
      ],
    });

    expect(buffer.latestHeartRate, {
      'bpm': 72,
      'rr_ms': [801, 815],
      'contact': true,
      'contact_supported': true,
      'connection_segment': 3,
      'host_monotonic_ns': '1000000001',
      'host_unix_ns': '1700000000000000001',
    });
    final ecg = buffer.takePolarEcg();
    expect(ecg, hasLength(1));
    expect(ecg.single['device_timestamp_ns'], '9007199254740993');
    expect(ecg.single['stream_run_id'], 4);
    expect(ecg.single['uv'], 12.5);
    final acc = buffer.takePolarAcc();
    expect(acc.single['device_timestamp_ns'], '9007199254740995');
    expect(acc.single['x_mg'], 1.0);
    expect(acc.single['y_mg'], -2.5);
  });

  test('each acquisition queue is bounded and reports dropped samples', () {
    final buffer = LanPreviewBuffer();
    for (var index = 0;
        index < LanPreviewBuffer.maxElasTechSamples + 3;
        index++) {
      buffer.acceptElasTech(notification(index));
    }
    final samples = buffer.takeElasTech();
    expect(samples, hasLength(LanPreviewBuffer.maxElasTechSamples));
    expect(samples.first['notification_index'], 131);
    expect(
      samples.last['notification_index'],
      LanPreviewBuffer.maxElasTechSamples + 2,
    );
    expect(buffer.droppedSamples['elastech'], 262);

    for (var index = 0;
        index < LanPreviewBuffer.maxPolarEcgSamples + 1;
        index++) {
      buffer.acceptPolar({
        'event': 'ecg',
        'samples': [
          {'timestamp_ns': index, 'uv': index},
        ],
      });
    }
    expect(
      buffer.takePolarEcg(),
      hasLength(LanPreviewBuffer.maxPolarEcgSamples),
    );
    expect(buffer.droppedSamples['polar_ecg'], 1);
  });

  test('OpenEarable values retain sensor timestamp and reject invalid values',
      () {
    final buffer = LanPreviewBuffer();
    buffer.acceptEarable(
      'earable_1',
      const SensorDoubleValue(values: [1.25, -2, 3], timestamp: 1234567),
      hostMonotonicNs: 1000000000,
      hostUnixNs: 1700000000000000000,
    );
    buffer.acceptEarable(
      'earable_1',
      const SensorValue(valueStrings: ['NaN'], timestamp: 1234568),
      hostMonotonicNs: 1000000001,
      hostUnixNs: 1700000000000000001,
    );

    expect(buffer.takeEarable('earable_1'), [
      {
        'device_timestamp': '1234567',
        'values': [1.25, -2.0, 3.0],
        'host_monotonic_ns': '1000000000',
        'host_unix_ns': '1700000000000000000',
      },
    ]);
    expect(buffer.takeEarable('unknown'), isEmpty);
  });
}
