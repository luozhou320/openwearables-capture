import 'package:open_earable_flutter/open_earable_flutter.dart';
import 'device_command.dart';

import 'command.dart';

class SyncTimeCommand extends DeviceCommand {
  SyncTimeCommand({required super.runtime}) : super(name: 'synchronize_time');

  @override
  Future<Map<String, dynamic>> execute(List<CommandParam> params) async {
    final wearable = await getWearable(params);
    final sync = requireWearableCapability<TimeSynchronizable>(
      wearable,
      action: name,
    );
    await sync.synchronizeTime();
    final diagnostics = sync is TimeSyncDiagnostics
        ? (sync as TimeSyncDiagnostics).lastTimeSyncMeasurement
        : null;
    return <String, dynamic>{
      'synchronized': sync.isTimeSynchronized,
      if (diagnostics != null) ...{
        'offset_applied': diagnostics.offsetApplied,
        'measurement': diagnostics.toJson(),
      },
    };
  }
}
