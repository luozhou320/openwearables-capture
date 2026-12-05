import 'package:flutter/material.dart';
import 'package:open_wearable/view_models/capture_timer_controller.dart';
import 'package:open_wearable/widgets/sensors/values/floating_capture_dock.dart';
import 'package:provider/provider.dart';

/// Shared spacing scale for the Sensors page tabs.
class SensorPageSpacing {
  static const double sectionGap = 8;
  static const double gridGap = 10;

  static const EdgeInsets pagePadding = EdgeInsets.all(10);
  static EdgeInsets pagePaddingWithBottomInset(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final hasFloatingDock =
        context.watch<CaptureTimerController?>()?.isRecording ?? false;
    final dockInset =
        hasFloatingDock ? FloatingCaptureDock.collapsedClearance : 0.0;
    return EdgeInsets.fromLTRB(10, 10, 10, 10 + bottomInset + dockInset);
  }

  static const EdgeInsets pageHeaderPadding =
      EdgeInsets.fromLTRB(10, 10, 10, 0);

  static const EdgeInsets pageListPadding =
      EdgeInsets.fromLTRB(10, sectionGap, 10, 10);
}
