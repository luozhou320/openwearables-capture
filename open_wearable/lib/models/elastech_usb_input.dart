import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:usb_serial/usb_serial.dart';

import 'capture_telemetry.dart';
import 'elastech_frame_decoder.dart';
import 'logger.dart';

export 'elastech_frame_decoder.dart';

/// Owns the Android USB port. Live monitoring and recording share decoded frames.
class ElasTechUsbInput extends ChangeNotifier {
  final telemetry = CaptureTelemetry();
  final _frames = StreamController<List<List<int>>>.broadcast(sync: true);
  UsbPort? _port;
  StreamSubscription<Uint8List>? _data;
  StreamSubscription<UsbEvent>? _events;
  Future<void>? _closing;
  bool _connecting = false;
  bool _disposed = false;
  String? error;

  Stream<List<List<int>>> get frames => _frames.stream;
  bool get connected => _port != null;
  bool get busy => _connecting || _closing != null;
  bool get connecting => _connecting;

  Future<void> connect() async {
    if (_disposed || busy || connected) return;
    _connecting = true;
    error = null;
    notifyListeners();
    UsbPort? port;
    try {
      final receivers = (await UsbSerial.listDevices())
          .where((device) => device.vid == 0x1a86 && device.pid == 0x7523)
          .toList();
      if (receivers.length != 1) {
        throw StateError('Connect exactly one ElasTech CH340 USB receiver.');
      }
      final receiver = receivers.single;
      port = await receiver.create(UsbSerial.CH34x);
      if (port == null || !await port.open()) {
        throw StateError('Could not open the ElasTech USB receiver.');
      }
      await port.setPortParameters(
        115200,
        UsbPort.DATABITS_8,
        UsbPort.STOPBITS_1,
        UsbPort.PARITY_NONE,
      );
      final input = port.inputStream;
      if (input == null) throw StateError('USB receiver has no input stream.');
      if (_disposed) {
        await _closePort(port);
        return;
      }
      telemetry.reset(isDemo: false);
      _port = port;
      final decoder = ElasTechFrameDecoder();
      _events = UsbSerial.usbEventStream?.listen(
        (event) {
          if (event.event == UsbEvent.ACTION_USB_DETACHED &&
              event.device?.deviceId == receiver.deviceId) {
            _lost('ElasTech USB receiver disconnected');
          }
        },
        onError: (Object error) {
          logger.w('Could not monitor USB detach events', error: error);
        },
      );
      _data = input.listen(
        (chunk) {
          final decoded = decoder.decode(chunk).toList();
          if (decoded.isEmpty) return;
          final elapsedUs = telemetry.nowUs;
          _frames.add(decoded);
          for (final frame in decoded) {
            telemetry.observe(
              'ElasTech USB',
              'ELASTECH',
              [(frame[1] << 8) | frame[2]],
              elapsedUs: elapsedUs,
              rateFieldRaw: frame[3],
            );
          }
        },
        onError: (Object error) => _lost('ElasTech USB input failed: $error'),
        onDone: () => _lost('ElasTech USB input ended'),
      );
    } catch (failure) {
      error = failure is StateError ? failure.message : failure.toString();
      if (_port != null) {
        await disconnect();
      } else if (port != null) {
        await _closePort(port);
      }
      rethrow;
    } finally {
      _connecting = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _lost(String message) {
    if (!connected || _disposed) return;
    error = message;
    unawaited(disconnect());
  }

  Future<void> disconnect() {
    if (_closing case final closing?) return closing;
    final port = _port;
    if (port == null) return Future<void>.value();
    _port = null;
    _closing = _close(port);
    if (!_disposed) {
      _frames
          .addError(StateError(error ?? 'ElasTech USB receiver disconnected'));
      telemetry.finish(stopClock: false);
      notifyListeners();
    }
    return _closing!;
  }

  Future<void> _close(UsbPort port) async {
    try {
      await Future.wait([
        if (_data != null) _data!.cancel(),
        if (_events != null) _events!.cancel(),
      ]);
    } catch (error) {
      logger.w('Could not stop monitoring the USB receiver', error: error);
    } finally {
      _data = null;
      _events = null;
      await _closePort(port);
      _closing = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _closePort(UsbPort port) async {
    try {
      await port.close();
    } catch (error) {
      logger.w('Could not close the USB receiver', error: error);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(disconnect());
    unawaited(_frames.close());
    telemetry.dispose();
    super.dispose();
  }
}
