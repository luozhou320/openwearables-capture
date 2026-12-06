import 'dart:ui';

class WearableDisconnectNotifier {
  final List<VoidCallback> _listeners = [];

  /// Platform-reported reason of the most recent disconnect (e.g. a GATT
  /// status or timeout description). Null when the platform did not report
  /// one or the disconnect was requested by the app itself.
  String? lastDisconnectReason;

  void addListener(VoidCallback listener) {
    _listeners.add(listener);
  }

  void notifyListeners({String? reason}) {
    lastDisconnectReason = reason;
    for (final listener in _listeners) {
      listener();
    }
  }
}
