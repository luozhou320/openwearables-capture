import 'sensor_configuration.dart';

/// Fresh device configuration reads and acknowledged writes with readback.
/// A matching configuration confirms routing settings, not SD file integrity.
abstract class SensorConfigurationReadback {
  Future<Map<SensorConfiguration, SensorConfigurationValue>>
      readSensorConfigurations({
    Duration timeout = const Duration(seconds: 5),
  });

  /// Writes only the supplied values, then waits for their device readback.
  /// Values must come from this device's supported configurations. No sampling
  /// rates or routing options are selected implicitly. A timeout is not a
  /// rollback: an already submitted native write may still complete.
  /// Later calls wait for that write to settle before issuing commands or
  /// confirming readback, and fail on timeout if it remains unresolved.
  Future<Map<SensorConfiguration, SensorConfigurationValue>>
      applySensorConfigurations(
    Map<SensorConfiguration, SensorConfigurationValue> requested, {
    Duration timeout = const Duration(seconds: 8),
  });
}
