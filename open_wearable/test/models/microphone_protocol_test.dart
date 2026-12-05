// Exercise the pinned SDK decoder against bytes emitted by the C firmware.
// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_earable_flutter/src/utils/sensor_scheme_parser/sensor_scheme_reader.dart';
import 'package:open_earable_flutter/src/utils/sensor_value_parser/v2_sensor_value_parser.dart';

void main() {
  test('official SDK preserves both PCM channels and timestamps from firmware',
      () {
    final fixture = jsonDecode(
      File('test/fixtures/microphone_v2_packet.json').readAsStringSync(),
    );
    final scheme = SensorScheme(2, 'Microphones', 2, null);
    scheme.components.addAll([
      Component(ParseType.uint16, 'MICROPHONE', 'OUTER', 'ADC'),
      Component(ParseType.uint16, 'MICROPHONE', 'INNER', 'ADC'),
    ]);
    final bytes = Uint8List.fromList(List<int>.from(fixture['packet']));
    final decoded = V2SensorValueParser.forFirmware('2.3.3')
        .parse(ByteData.sublistView(bytes), [scheme]);
    expect(decoded, hasLength(4));
    for (var i = 0; i < decoded.length; i++) {
      expect(decoded[i]['timestamp'], 1000000 + 125 * i);
      final group = decoded[i]['MICROPHONE'] as Map<String, dynamic>;
      final actual = ['OUTER', 'INNER']
          .map((axis) => (group[axis] as num).toInt().toSigned(16))
          .toList();
      expect(actual, fixture['signed_pcm'][i]);
    }
  });
}
