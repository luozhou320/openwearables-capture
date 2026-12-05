import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/audio_input_source.dart';

void main() {
  group('AudioInputSource', () {
    test('classifies common microphone labels for display', () {
      expect(
        classifyAudioInputSourceLabel('OpenEarable Ring Microphone'),
        AudioInputSourceKind.wearable,
      );
      expect(
        classifyAudioInputSourceLabel('Bluetooth Headset'),
        AudioInputSourceKind.bluetooth,
      );
      expect(
        classifyAudioInputSourceLabel('Built-in Phone Microphone'),
        AudioInputSourceKind.builtIn,
      );
      expect(
        classifyAudioInputSourceLabel('USB Audio Interface'),
        AudioInputSourceKind.external,
      );
      expect(
        classifyAudioInputSourceLabel('USB Headset'),
        AudioInputSourceKind.external,
      );
      expect(
        classifyAudioInputSourceLabel('DJI Mic Mobile Receiver'),
        AudioInputSourceKind.external,
      );
      expect(
        classifyAudioInputSourceLabel('Studio Microphone'),
        AudioInputSourceKind.unknown,
      );
    });

    test('falls back to Android AudioDeviceInfo type prefix in source id', () {
      expect(
        classifyAudioInputSource(
          id: '22:card=2;device=0',
          label: 'Mobile Receiver',
        ),
        AudioInputSourceKind.external,
      );
      expect(
        classifyAudioInputSource(
          id: '11:card=1;device=0',
          label: 'Generic Audio',
        ),
        AudioInputSourceKind.external,
      );
      expect(
        classifyAudioInputSource(
          id: '7:AA:BB:CC:DD:EE:FF',
          label: 'Generic Audio',
        ),
        AudioInputSourceKind.bluetooth,
      );
      expect(
        classifyAudioInputSource(
          id: '15:bottom',
          label: 'Bottom Mic',
        ),
        AudioInputSourceKind.builtIn,
      );
    });

    test('represents the system default as an app-owned synthetic source', () {
      expect(AudioInputSource.systemDefault.isSystemDefault, isTrue);
      expect(
        AudioInputSource.systemDefault.kind,
        AudioInputSourceKind.systemDefault,
      );
    });
  });
}
