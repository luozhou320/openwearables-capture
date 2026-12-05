/// Describes an audio input that can be used for local audio recordings.
///
/// The app owns this model instead of exposing the recorder plugin's device
/// type through the UI. That keeps persisted selections and widgets isolated
/// from platform plugin implementation details.
class AudioInputSource {
  /// Stable identifier used by the platform recorder to select this source.
  final String id;

  /// Human-readable label surfaced by the platform.
  final String label;

  /// Coarse category used for icons and explanatory UI.
  final AudioInputSourceKind kind;

  /// Whether this option delegates source selection to the operating system.
  final bool isSystemDefault;

  const AudioInputSource({
    required this.id,
    required this.label,
    required this.kind,
    this.isSystemDefault = false,
  });

  /// The synthetic source that lets the OS pick its current default input.
  static const systemDefault = AudioInputSource(
    id: '__system_default_audio_input__',
    label: 'System Default',
    kind: AudioInputSourceKind.systemDefault,
    isSystemDefault: true,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AudioInputSource &&
        other.id == id &&
        other.label == label &&
        other.kind == kind &&
        other.isSystemDefault == isSystemDefault;
  }

  @override
  int get hashCode => Object.hash(id, label, kind, isSystemDefault);
}

/// Coarse audio input categories used to keep UI copy and icons consistent.
enum AudioInputSourceKind {
  systemDefault,
  builtIn,
  bluetooth,
  wearable,
  external,
  unknown,
}

/// Classifies a platform microphone label for display purposes.
AudioInputSourceKind classifyAudioInputSourceLabel(String label) {
  final normalized = label.toLowerCase();
  if (normalized.contains('openearable') ||
      normalized.contains('open earable') ||
      normalized.contains('wearable')) {
    return AudioInputSourceKind.wearable;
  }
  if (normalized.contains('usb') ||
      normalized.contains('wired') ||
      normalized.contains('external') ||
      normalized.contains('line in') ||
      normalized.contains('dji')) {
    return AudioInputSourceKind.external;
  }
  if (normalized.contains('bluetooth') ||
      normalized.contains('ble') ||
      normalized.contains('headset') ||
      normalized.contains('airpods')) {
    return AudioInputSourceKind.bluetooth;
  }
  if (normalized.contains('built-in') ||
      normalized.contains('builtin') ||
      RegExp(r'\bphone\b').hasMatch(normalized) ||
      normalized.contains('internal')) {
    return AudioInputSourceKind.builtIn;
  }
  return AudioInputSourceKind.unknown;
}

/// Classifies a platform audio input using both its label and Android type prefix.
///
/// `record_android` encodes Android `AudioDeviceInfo.type` in the `id` prefix
/// (`"<type>:<address>"`, e.g. `11:`/`12:`/`22:` for USB inputs, `7:`/`8:`/`26:`
/// for Bluetooth, `15:` for built-in mic).
AudioInputSourceKind classifyAudioInputSource({
  required String id,
  required String label,
}) {
  final fromLabel = classifyAudioInputSourceLabel(label);
  if (fromLabel != AudioInputSourceKind.unknown) {
    return fromLabel;
  }
  final colonIndex = id.indexOf(':');
  if (colonIndex > 0) {
    final androidType = int.tryParse(id.substring(0, colonIndex));
    switch (androidType) {
      case 11: // TYPE_USB_DEVICE
      case 12: // TYPE_USB_ACCESSORY
      case 22: // TYPE_USB_HEADSET
      case 3: // TYPE_WIRED_HEADSET
      case 5: // TYPE_LINE_ANALOG
      case 6: // TYPE_LINE_DIGITAL
      case 19: // TYPE_AUX_LINE
        return AudioInputSourceKind.external;
      case 7: // TYPE_BLUETOOTH_SCO
      case 8: // TYPE_BLUETOOTH_A2DP
      case 26: // TYPE_BLE_HEADSET
      case 27: // TYPE_BLE_SPEAKER
      case 30: // TYPE_BLE_BROADCAST
        return AudioInputSourceKind.bluetooth;
      case 15: // TYPE_BUILTIN_MIC
        return AudioInputSourceKind.builtIn;
    }
  }
  return AudioInputSourceKind.unknown;
}
