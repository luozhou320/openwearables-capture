import 'package:flutter/material.dart';
import 'package:open_wearable/widgets/capture_shell/capture_shell_page.dart';

/// Legacy entry point kept for the router and deep links. The app now uses
/// the dark-instrument shell with four destinations (Capture / Live Data /
/// Data / Settings); legacy section indices are mapped onto them.
class HomePage extends StatelessWidget {
  final int initialSectionIndex;

  const HomePage({super.key, this.initialSectionIndex = 0});

  int _mapLegacyIndex(int index) {
    return switch (index) {
      0 => 0, // Overview → Capture
      1 => 0, // Devices → Capture (connection lives in the connect sheet)
      2 => 0, // Sensors → Capture (advanced pages are pushed routes)
      3 => 3, // Settings
      _ => 0,
    };
  }

  @override
  Widget build(BuildContext context) {
    return CaptureShellPage(initialIndex: _mapLegacyIndex(initialSectionIndex));
  }
}
