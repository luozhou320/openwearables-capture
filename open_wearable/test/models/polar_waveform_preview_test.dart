import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/polar_waveform_preview.dart';

void main() {
  Map<String, dynamic> event(
    String type,
    List<Map<String, Object>> samples, {
    int segment = 1,
    int run = 1,
  }) =>
      {
        'event': type,
        'connection_segment': segment,
        'stream_run_id': run,
        'samples': samples,
      };

  test('keeps only timestamped finite ECG and ACC samples', () {
    final preview = PolarWaveformPreview();
    preview.acceptEvent(
      event('ecg', [
        {'timestamp_ns': 1000000000, 'uv': -321},
        {'uv': 999},
        {'timestamp_ns': 1001000000, 'uv': double.nan},
        {'timestamp_ns': 1002000000, 'uv': 450},
      ]),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    preview.acceptEvent(
      event('acc', [
        {'timestamp_ns': 1000000000, 'x_mg': -300, 'y_mg': 0, 'z_mg': 400},
        {'timestamp_ns': 1005000000, 'x_mg': 0, 'y_mg': 0, 'z_mg': 1000},
        {'timestamp_ns': 1006000000, 'x_mg': 0, 'y_mg': 0},
      ]),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );

    expect(preview.ecgSamples.map((sample) => sample.uv), [-321, 450]);
    expect(
      preview.ecgSamples.map((sample) => sample.timestampNs),
      [1000000000, 1002000000],
    );
    expect(preview.accSamples, hasLength(2));
    expect(preview.latestAcc!.zMg, 1000);
    expect(preview.accSamples.first.connectionSegment, 1);
    expect(preview.revision, 2);
  });

  test('bounds both streams by device-time window and sample count', () {
    final preview = PolarWaveformPreview();
    preview.acceptEvent(
      event('ecg', [
        for (var index = 0; index < 1300; index++)
          {'timestamp_ns': index * 8000000, 'uv': index},
      ]),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    expect(preview.ecgSamples.length, lessThanOrEqualTo(1024));
    expect(
      preview.latestEcg!.timestampNs - preview.ecgSamples.first.timestampNs,
      lessThanOrEqualTo(5000000000),
    );

    preview.acceptEvent(
      event('acc', [
        for (var index = 0; index < 2100; index++)
          {
            'timestamp_ns': 2000000000,
            'x_mg': index,
            'y_mg': 0,
            'z_mg': 1000,
          },
      ]),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    expect(preview.accSamples.length, 2048);
    expect(preview.accSamples.first.xMg, 52);
  });

  test('separates stream runs and connection segments without cross-linking',
      () {
    final preview = PolarWaveformPreview();
    preview.acceptEvent(
      event('ecg', [
        {'timestamp_ns': 1000000000, 'uv': 10},
      ]),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    preview.acceptEvent(
      event('acc', [
        {'timestamp_ns': 1000000000, 'x_mg': 1, 'y_mg': 2, 'z_mg': 3},
      ]),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    preview.acceptEvent(
      event(
        'ecg',
        [
          {'timestamp_ns': 2000000000, 'uv': 20},
        ],
        segment: 2,
      ),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    expect(preview.ecgSamples.single.uv, 20);
    expect(preview.accSamples.single.xMg, 1);

    preview.acceptEvent(
      event(
        'acc',
        [
          {'timestamp_ns': 2000000000, 'x_mg': 4, 'y_mg': 5, 'z_mg': 6},
        ],
        run: 2,
      ),
      fallbackConnectionSegment: 0,
      fallbackStreamRunId: 0,
    );
    expect(preview.accSamples.single.xMg, 4);

    preview.clear();
    expect(preview.hasSamples, isFalse);
    expect(preview.revision, 5);
  });
}
