/// Preparation and live-health states shown by the recording cockpit.
///
/// A Bluetooth connection alone is not considered ready: each producer marks
/// the device ready only after the checks relevant to that input have passed.
enum CaptureDeviceReadinessState {
  waiting,
  preparing,
  ready,
  warning,
  error,
}

class CaptureDeviceReadiness {
  const CaptureDeviceReadiness({
    required this.id,
    required this.name,
    required this.state,
    required this.detail,
  });

  final String id;
  final String name;
  final CaptureDeviceReadinessState state;
  final String detail;

  bool get isReady => state == CaptureDeviceReadinessState.ready;
  bool get isError => state == CaptureDeviceReadinessState.error;

  CaptureDeviceReadiness copyWith({
    CaptureDeviceReadinessState? state,
    String? detail,
    String? name,
  }) {
    return CaptureDeviceReadiness(
      id: id,
      name: name ?? this.name,
      state: state ?? this.state,
      detail: detail ?? this.detail,
    );
  }
}
