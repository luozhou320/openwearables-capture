/// Protocol rule for real (non-demo) capture sessions: both OpenEarable
/// earbuds, the ElasTech belt, the Polar H10 and a working breath-sound
/// audio input (DJI Mic 2) are all mandatory, and a participant with an
/// active visit must be selected.
/// Demo replay is exempt — it exists to exercise the dashboard without
/// hardware and is visibly marked as synthetic.
class RequiredCaptureInputs {
  const RequiredCaptureInputs._();

  /// Display names of the required inputs that are not ready yet, in wall
  /// order. An empty list means every required device input is live.
  static List<String> missingDevices({
    required int earableCount,
    required bool beltReady,
    required bool polarConnected,
    required bool audioReady,
  }) {
    return [
      if (earableCount < 2) 'OpenEarable ×2',
      if (!beltReady) 'ElasTech',
      if (!polarConnected) 'Polar H10',
      if (!audioReady) 'Breath sound',
    ];
  }

  /// Whether the participant side of the gate is satisfied.
  static bool participantReady({
    required bool participantSelected,
    required bool visitActive,
  }) =>
      participantSelected && visitActive;
}
