/// Defines an interface for objects that can be synchronized with a time source.
abstract class TimeSynchronizable {
  /// Whether an offset write succeeded on the current connection. This is
  /// software clock alignment, not shared sampling clocks or measured accuracy.
  bool get isTimeSynchronized;

  Future<void> synchronizeTime();
}
