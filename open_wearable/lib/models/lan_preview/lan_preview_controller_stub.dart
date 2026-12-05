import 'package:flutter/foundation.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';

import 'lan_preview_state.dart';

class LanPreviewController extends ChangeNotifier {
  LanPreviewController({bool autoInitialize = true});

  static bool get supported => false;
  LanPreviewState get state => LanPreviewState.disabled;
  bool get enabled => false;
  String? get error => null;
  String? get token => null;
  String? get host => null;
  String? get url => null;
  int get clientCount => 0;

  Future<void> initialize() async {}
  Future<void> setEnabled(bool value) async {}
  Future<void> regenerateToken() async {}

  void updateSources({
    required WearablesProvider wearablesProvider,
    required SensorRecorderProvider recorderProvider,
    required ElasTechBleDiagnosticController elastech,
  }) {}
}
