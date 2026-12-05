import 'dart:collection';

import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';

/// Bounded hand-off between acquisition callbacks and the LAN sender.
///
/// Every sample keeps the time supplied by its source. In particular, all
/// ElasTech frames in one notification retain that notification's host time;
/// no per-frame device time is invented.
class LanPreviewBuffer {
  static const maxElasTechSamples = 256;
  static const maxPolarEcgSamples = 512;
  static const maxPolarAccSamples = 768;
  static const maxEarableSamplesPerDevice = 128;

  final Queue<Map<String, Object?>> _elastech = Queue();
  final Queue<Map<String, Object?>> _ecg = Queue();
  final Queue<Map<String, Object?>> _acc = Queue();
  final Map<String, Queue<Map<String, Object?>>> _earable = {};
  final Map<String, int> _dropped = {
    'elastech': 0,
    'polar_ecg': 0,
    'polar_acc': 0,
    'openearable': 0,
  };
  Map<String, Object?>? _latestHeartRate;

  Map<String, Object?>? get latestHeartRate => _latestHeartRate;
  Map<String, int> get droppedSamples => Map.unmodifiable(_dropped);

  void clear() {
    _elastech.clear();
    _ecg.clear();
    _acc.clear();
    _earable.clear();
    _latestHeartRate = null;
  }

  void acceptElasTech(ElasTechBleNotification notification) {
    for (var index = 0; index < notification.frames.length; index++) {
      final frame = notification.frames[index];
      if (frame.length != 5) continue;
      _addBounded(_elastech, 'elastech', maxElasTechSamples, {
        'raw': (frame[1] << 8) | frame[2],
        'rate': frame[3],
        'notification_index': notification.notificationIndex,
        'frame_index': index,
        'connection_segment': notification.connectionSegment,
        'host_monotonic_ns': _timeString(notification.hostMonotonicNs),
        'host_unix_ns': _timeString(notification.hostUnixNs),
        'device_timestamp_ns': null,
      });
    }
  }

  void acceptPolar(Map<String, dynamic> event) {
    final type = event['event'];
    final hostUnixNs = _timeString(event['host_unix_ns']);
    final hostMonotonicNs = _timeString(event['host_monotonic_ns']);
    final segment = event['connection_segment'];
    final run = event['stream_run_id'];
    if (type == 'hr') {
      final rawSamples = event['samples'] as List? ?? const [];
      if (rawSamples.isEmpty || rawSamples.last is! Map) return;
      final sample = rawSamples.last as Map;
      _latestHeartRate = {
        'bpm': sample['bpm'],
        'rr_ms': List<int>.from(sample['rr_ms'] as List? ?? const []),
        'contact': sample['contact'],
        'contact_supported': sample['contact_supported'],
        'connection_segment': segment,
        'host_monotonic_ns': hostMonotonicNs,
        'host_unix_ns': hostUnixNs,
      };
      return;
    }
    if (type != 'ecg' && type != 'acc') return;
    final samples = event['samples'] as List? ?? const [];
    for (final raw in samples) {
      if (raw is! Map) continue;
      final timestamp = raw['timestamp_ns'];
      if (timestamp is! int) continue;
      final common = <String, Object?>{
        'device_timestamp_ns': _timeString(timestamp),
        'connection_segment': segment,
        'stream_run_id': run,
        'host_monotonic_ns': hostMonotonicNs,
        'host_unix_ns': hostUnixNs,
      };
      if (type == 'ecg') {
        final value = raw['uv'];
        if (!_finite(value)) continue;
        _addBounded(_ecg, 'polar_ecg', maxPolarEcgSamples, {
          ...common,
          'uv': (value as num).toDouble(),
        });
      } else {
        final x = raw['x_mg'];
        final y = raw['y_mg'];
        final z = raw['z_mg'];
        if (!_finite(x) || !_finite(y) || !_finite(z)) continue;
        _addBounded(_acc, 'polar_acc', maxPolarAccSamples, {
          ...common,
          'x_mg': (x as num).toDouble(),
          'y_mg': (y as num).toDouble(),
          'z_mg': (z as num).toDouble(),
        });
      }
    }
  }

  void acceptEarable(
    String previewKey,
    SensorValue value, {
    required int hostMonotonicNs,
    required int hostUnixNs,
  }) {
    final values = <double>[];
    for (final raw in value.valueStrings) {
      final parsed = num.tryParse(raw);
      if (parsed == null || !parsed.isFinite) return;
      values.add(parsed.toDouble());
    }
    final queue = _earable.putIfAbsent(
      previewKey,
      Queue<Map<String, Object?>>.new,
    );
    _addBounded(queue, 'openearable', maxEarableSamplesPerDevice, {
      'device_timestamp': value.timestamp.toString(),
      'values': values,
      'host_monotonic_ns': hostMonotonicNs.toString(),
      'host_unix_ns': hostUnixNs.toString(),
    });
  }

  List<Map<String, Object?>> takeElasTech() => _take(_elastech);
  List<Map<String, Object?>> takePolarEcg() => _take(_ecg);
  List<Map<String, Object?>> takePolarAcc() => _take(_acc);

  List<Map<String, Object?>> takeEarable(String previewKey) =>
      _take(_earable[previewKey]);

  static List<Map<String, Object?>> _take(
    Queue<Map<String, Object?>>? queue,
  ) {
    if (queue == null || queue.isEmpty) return const [];
    final result = queue.toList(growable: false);
    queue.clear();
    return result;
  }

  void _addBounded(
    Queue<Map<String, Object?>> queue,
    String dropKey,
    int maximum,
    Map<String, Object?> sample,
  ) {
    while (queue.length >= maximum) {
      queue.removeFirst();
      _dropped[dropKey] = (_dropped[dropKey] ?? 0) + 1;
    }
    queue.add(sample);
  }

  static bool _finite(Object? value) => value is num && value.isFinite;
  static String? _timeString(Object? value) =>
      value is int ? value.toString() : null;
}
