import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../view_models/sensor_recorder_provider_facade.dart';
import 'audio_input_source.dart';
import 'elastech_ble_diagnostic.dart';

/// Remembers which capture inputs were live and brings them back on the next
/// launch: Polar H10, ElasTech belt, and the audio-input toggle plus source.
///
/// Persistence is passive: a listener on the recorder snapshots successful
/// connections, so any connect path (device page, restore itself) is covered.
/// Restores are best-effort — failures surface through the normal device
/// tiles instead of blocking startup.
class StartupConnectionRestore {
  StartupConnectionRestore({
    SharedPreferences? preferences,
    Future<void> Function(String deviceId)? polarConnect,
    Future<void> Function()? beltConnect,
    Future<void> Function(bool enabled)? audioSetEnabled,
    Future<void> Function(AudioInputSource? source)? audioSelectSource,
    Future<bool> Function()? audioApplySource,
  })  : _preferencesOverride = preferences,
        _polarConnect = polarConnect,
        _beltConnect = beltConnect,
        _audioSetEnabled = audioSetEnabled,
        _audioSelectSource = audioSelectSource,
        _audioApplySource = audioApplySource;

  static const polarDeviceKey = 'startup_restore.polar_device_id';
  static const beltConnectedKey = 'startup_restore.elastech_connected';
  static const audioEnabledKey = 'startup_restore.audio_enabled';
  static const audioSourceIdKey = 'startup_restore.audio_source_id';
  static const audioSourceLabelKey = 'startup_restore.audio_source_label';

  final SharedPreferences? _preferencesOverride;
  final Future<void> Function(String deviceId)? _polarConnect;
  final Future<void> Function()? _beltConnect;
  final Future<void> Function(bool enabled)? _audioSetEnabled;
  final Future<void> Function(AudioInputSource? source)? _audioSelectSource;
  final Future<bool> Function()? _audioApplySource;

  SensorRecorderProvider? _recorder;
  ElasTechBleDiagnosticController? _belt;
  SharedPreferences? _prefs;

  /// True while [restore] runs. Restoring briefly selects the system default
  /// before applying the remembered source; without this guard the listener
  /// snapshot would overwrite the remembered source before it is read.
  bool _restoring = false;

  /// [belt] is passed explicitly because the recorder only exposes its belt
  /// controller on Android, while the belt itself is injected by main.dart on
  /// every platform.
  Future<void> attach(
    SensorRecorderProvider recorder, {
    ElasTechBleDiagnosticController? belt,
  }) async {
    _recorder = recorder;
    _belt = belt;
    _prefs = _preferencesOverride ?? await SharedPreferences.getInstance();
    recorder.addListener(_persistSnapshot);
    await restore();
    _persistSnapshot();
  }

  void dispose() {
    _recorder?.removeListener(_persistSnapshot);
    _recorder = null;
  }

  void _persistSnapshot() {
    final recorder = _recorder;
    final prefs = _prefs;
    if (recorder == null || prefs == null || _restoring) return;

    final polar = recorder.polarSdk;
    final polarId = polar.connected ? polar.deviceId : null;
    if (polarId != null && polarId != prefs.getString(polarDeviceKey)) {
      unawaited(prefs.setString(polarDeviceKey, polarId));
    }

    if ((_belt ?? recorder.elastechBleInput)?.connected == true &&
        prefs.getBool(beltConnectedKey) != true) {
      unawaited(prefs.setBool(beltConnectedKey, true));
    }

    final selected = recorder.selectedAudioInputSource;
    final enabled = selected != null;
    if (prefs.getBool(audioEnabledKey) != enabled) {
      unawaited(prefs.setBool(audioEnabledKey, enabled));
    }
    if (selected != null &&
        (prefs.getString(audioSourceIdKey) != selected.id ||
            prefs.getString(audioSourceLabelKey) != selected.label)) {
      unawaited(prefs.setString(audioSourceIdKey, selected.id));
      unawaited(prefs.setString(audioSourceLabelKey, selected.label));
    }
  }

  Future<void> restore() async {
    final recorder = _recorder;
    final prefs = _prefs;
    if (recorder == null || prefs == null) return;
    if (recorder.isRecordingLocked) return;

    _restoring = true;
    try {
      final polar = recorder.polarSdk;
      final polarId = prefs.getString(polarDeviceKey);
      if (polarId != null &&
          !polar.connected &&
          !polar.connecting &&
          polar.deviceId == null) {
        unawaited(
          (_polarConnect?.call(polarId) ?? polar.connect(polarId))
              .catchError((Object _) {}),
        );
      }

      final belt = _belt ?? recorder.elastechBleInput;
      if ((prefs.getBool(beltConnectedKey) ?? false) &&
          belt != null &&
          !belt.connected &&
          !belt.connecting) {
        unawaited(
          (_beltConnect?.call() ?? belt.connectSmartH())
              .catchError((Object _) {}),
        );
      }

      if (prefs.getBool(audioEnabledKey) ?? false) {
        await _restoreAudioInput(recorder, prefs);
      }
    } finally {
      _restoring = false;
    }
  }

  Future<void> _restoreAudioInput(
    SensorRecorderProvider recorder,
    SharedPreferences prefs,
  ) async {
    try {
      // Read the memory before enabling audio: enabling selects the system
      // default first, which listeners may persist.
      final rememberedId = prefs.getString(audioSourceIdKey);
      final rememberedLabel = prefs.getString(audioSourceLabelKey);
      await (_audioSetEnabled?.call(true) ??
          recorder.setAudioInputEnabled(true));
      if (rememberedId != null &&
          rememberedId != AudioInputSource.systemDefault.id) {
        // Prefer the live platform entry; otherwise keep the remembered
        // identity so the wall flags it as missing instead of silently
        // falling back to another microphone.
        AudioInputSource? remembered;
        for (final source in recorder.audioInputSources) {
          if (source.id == rememberedId) {
            remembered = source;
            break;
          }
        }
        remembered ??= AudioInputSource(
          id: rememberedId,
          label: rememberedLabel ?? rememberedId,
          kind: AudioInputSourceKind.unknown,
        );
        await (_audioSelectSource?.call(remembered) ??
            recorder.selectAudioInputSource(remembered));
      }
      await (_audioApplySource?.call() ??
          recorder.applySelectedAudioInputSource());
    } catch (error) {
      // Best-effort: the wall tile reflects whatever state was reached.
    }
  }
}
