import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_earable_flutter/open_earable_flutter.dart' hide logger;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../models/audio_input_source.dart';
import '../models/capture_device_readiness.dart';
import '../models/labels/label_sensor.dart';
import '../models/logger.dart';
import '../models/research_capture.dart';
import '../models/capture_telemetry.dart';
import '../models/elastech_ble_diagnostic.dart';
import '../models/earable_sd_session.dart';
import '../models/polar_sdk_controller.dart';
import '../models/research_demo.dart';
import '../models/research_participant.dart';
import '../models/research_participant_registry.dart';
import '../models/sensor_streams.dart';
import '../widgets/sensors/local_recorder/local_recorder_models.dart';
import 'audio_input_controller.dart';
import 'sensor_configuration_provider.dart';

/// Runtime recorder state for connected wearables and sensors.
///
/// Needs:
/// - Connected wearables (optionally with `SensorManager` capability).
/// - Writable target directory for CSV output.
///
/// Does:
/// - Builds/owns per-wearable recorder maps.
/// - Starts/stops all active recorder streams.
/// - Keeps recording behavior consistent across wearable reconnects.
/// - Synchronizes recorder registration with the connected wearable set.
///
/// Provides:
/// - Recording status (`isRecording`, `recordingStart`, etc.).
/// - Recorder access used by recorder UI pages.
class SensorRecorderProvider with ChangeNotifier {
  final Map<Wearable, Map<Sensor, Recorder>> _recorders = {};
  final Map<String, String> _recordingFilepathsBySensorIdentity = {};
  Future<void> _pendingSynchronization = Future<void>.value();
  bool _disposed = false;
  AudioInputController? _audioInput;
  final AudioInputPlatform? _audioInputPlatform;
  ResearchCapture? _researchCapture;
  Future<void>? _closingResearchCapture;
  final CaptureTelemetry captureTelemetry = CaptureTelemetry();
  PolarSdkController? _polarController;
  ElasTechBleDiagnosticController? _elastechBleInput;
  bool _ownsElasTechBleInput = false;
  bool _elastechListenerAttached = false;
  ResearchDemo? _demo;
  EarableSdSession? _earableSdSession;
  Map<String, SensorConfigurationProvider> Function()?
      sensorConfigurationsForCapture;
  final Map<String, Map<SensorConfiguration, SensorConfigurationValue>>
      _sdSelections = {};
  bool _recordPhoneAudio = false;
  // Latched per session so the live health row survives a mid-recording
  // belt disconnect (belt.recording only tracks the diagnostic log).
  bool _sessionIncludesBelt = false;
  @visibleForTesting
  set debugSessionIncludesBelt(bool value) => _sessionIncludesBelt = value;
  bool get usesEarableSdStorage =>
      (_earableSdSession?.isNotEmpty ?? false) ||
      _recorders.keys.any(EarableSdSession.supports);
  final Set<TimeSyncDiagnostics> _lockedDeviceClocks = {};
  final Set<Future<void>> _pendingWearableStarts = {};
  Future<void>? _timingProbe;
  bool _closingTiming = false;
  StreamSubscription<dynamic>? _audioTimingSubscription;
  final Set<String> _audioRecordingPaths = {};
  bool isDemoSession = false;
  PolarSdkController get polarSdk {
    _polarController ??= PolarSdkController(
      onEvent: (event) {
        if (!isDemoSession) _researchCapture?.observeExternal(event);
      },
    )..addListener(_notifyListenersIfActive);
    return _polarController!;
  }

  SensorRecorderProvider({
    Future<Directory> Function()? participantDirectory,
    ElasTechBleDiagnosticController? elastechBleInput,
    AudioInputPlatform? audioInputPlatform,
  })  : _participantDirectory =
            participantDirectory ?? getApplicationSupportDirectory,
        _audioInputPlatform = audioInputPlatform {
    _elastechBleInput = elastechBleInput;
  }

  final Future<Directory> Function() _participantDirectory;
  ResearchParticipantRegistry _participants =
      const ResearchParticipantRegistry();
  ResearchParticipantRegistry get participants => _participants;
  File? _participantFile;
  Future<void>? _loadingParticipants;
  bool _savingParticipants = false;
  bool get isParticipantChangePending =>
      _loadingParticipants != null || _savingParticipants;
  String? _participantLoadError;
  String? get participantLoadError => _participantLoadError;

  ResearchParticipant? _researchParticipant;
  ResearchParticipant? get researchParticipant => _researchParticipant;

  Future<void> loadResearchParticipants() {
    if (_participantFile != null) return Future<void>.value();
    if (_loadingParticipants case final pending?) return pending;
    final load = _loadingParticipants = _loadResearchParticipants();
    _notifyListenersIfActive();
    return load;
  }

  Future<void> _loadResearchParticipants() async {
    _participantLoadError = null;
    try {
      final directory = await _participantDirectory();
      final file = File('${directory.path}/research_participants.json');
      if (await file.exists()) {
        _participants = ResearchParticipantRegistry.fromJson(
          jsonDecode(await file.readAsString()) as Map<String, dynamic>,
        );
      }
      _participantFile = file;
      _updateParticipantPreview();
    } catch (_) {
      _participantLoadError = 'Could not load saved participants. Try again.';
    } finally {
      _loadingParticipants = null;
      _notifyListenersIfActive();
    }
  }

  Future<void> _writeParticipants(ResearchParticipantRegistry updated) async {
    final file = _participantFile;
    if (file == null) throw StateError('Participant storage is unavailable.');
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(updated.toJson()), flush: true);
    await temporary.rename(file.path);
    _participants = updated;
  }

  Future<void> _changeParticipants(
    ResearchParticipantRegistry Function(ResearchParticipantRegistry) change,
  ) async {
    if (isRecordingLocked || isParticipantChangePending) {
      throw StateError('Participant changes are currently locked.');
    }
    _savingParticipants = true;
    _notifyListenersIfActive();
    try {
      await _writeParticipants(change(_participants));
      _updateParticipantPreview();
    } finally {
      _savingParticipants = false;
      _notifyListenersIfActive();
    }
  }

  Future<void> saveParticipantProfile(ResearchParticipantProfile profile) =>
      _changeParticipants((registry) => registry.saveProfile(profile));

  Future<void> selectParticipantProfile(String? id) =>
      _changeParticipants((registry) => registry.select(id));

  Future<void> startParticipantVisit(double heightCm, double weightKg) =>
      _changeParticipants(
        (registry) => registry.startVisit(heightCm, weightKg, DateTime.now()),
      );

  Future<void> resumeParticipantVisit() =>
      _changeParticipants((registry) => registry.resumeLatestVisit());

  void _updateParticipantPreview() {
    final profile = _participants.selectedProfile;
    final visit = _participants.activeVisit;
    _setParticipantPreview(
      visit?.participant ??
          (profile == null
              ? null
              : ResearchParticipant(
                  id: profile.id,
                  ageYears: profile.ageAt(DateTime.now()),
                )),
    );
  }

  void setResearchParticipant(ResearchParticipant? participant) {
    if (isRecordingLocked || isParticipantChangePending) {
      throw StateError('Participant is locked during recording.');
    }
    _setParticipantPreview(participant);
  }

  void _setParticipantPreview(ResearchParticipant? participant) {
    if (_researchParticipant?.id == participant?.id &&
        _researchParticipant?.ageYears == participant?.ageYears) {
      return;
    }
    _researchParticipant = participant;
    if (_polarController case final controller?) {
      controller.resetHeartRatePreview();
    } else {
      _notifyListenersIfActive();
    }
  }

  bool get hasOfficialPolarInput => _polarController?.connected ?? false;
  static const _researchService = MethodChannel(
    'edu.kit.teco.openWearable/research_recording',
  );
  static const _hostClock = MethodChannel(
    'edu.kit.teco.openWearable/host_clock',
  );
  Timer? _clockAnchorTimer;
  bool _researchServiceActive = false;
  bool _starting = false;
  bool _stopping = false;
  bool _preparing = false;
  bool _prepared = false;
  bool _preparationCancelRequested = false;
  String? _preparedVisitId;
  String? _preparedRecordingId;
  List<CaptureDeviceReadiness> _deviceReadiness = [];

  bool get isPreparing => _preparing;
  bool get isPrepared => _prepared;
  bool get preparationCancelRequested => _preparationCancelRequested;
  List<CaptureDeviceReadiness> get deviceReadiness =>
      List.unmodifiable(_deviceReadiness);
  bool get allDevicesReady =>
      _deviceReadiness.every((device) => device.isReady);

  /// Live health for the full-screen cockpit. These states describe transport
  /// and data arrival, never cross-device sampling synchronization accuracy.
  List<CaptureDeviceReadiness> get liveDeviceHealth {
    if (isDemoSession && _isRecording) {
      return const [
        CaptureDeviceReadiness(
          id: 'demo',
          name: 'Demo replay',
          state: CaptureDeviceReadinessState.ready,
          detail: 'Synthetic data receiving',
        ),
      ];
    }
    if (!_isRecording) return deviceReadiness;
    final health = <CaptureDeviceReadiness>[];
    for (final device in _earableSdSession?.metadata ?? const []) {
      final connected = device['bluetooth_connected'] == true;
      final status = device['status']?.toString() ?? '';
      final state = !connected || status.contains('unknown')
          ? CaptureDeviceReadinessState.error
          : status == 'recording_configuration_confirmed' ||
                  status == 'recording_configuration_confirmed_after_reconnect'
              ? CaptureDeviceReadinessState.ready
              : CaptureDeviceReadinessState.warning;
      health.add(
        CaptureDeviceReadiness(
          id: device['device_id']!.toString(),
          name: device['device_name']?.toString() ?? 'OpenEarable',
          state: state,
          detail: !connected
              ? 'Bluetooth disconnected; SD state unknown'
              : state == CaptureDeviceReadinessState.ready
                  ? 'SD recording confirmed'
                  : device['error']?.toString() ?? 'SD state needs attention',
        ),
      );
    }
    final belt = _elastechBleInput;
    if (belt != null && (belt.recording || _sessionIncludesBelt)) {
      final last = belt.lastNotification;
      // lastNotification.hostUnixNs is nanoseconds; compare in microseconds.
      final lastUnixUs = last == null ? null : last.hostUnixNs ~/ 1000;
      final stale = lastUnixUs == null ||
          DateTime.now().microsecondsSinceEpoch - lastUnixUs >= 2000000;
      health.add(
        CaptureDeviceReadiness(
          id: 'elastech',
          name: 'ElasTech',
          state: !belt.connected || !belt.notificationReady
              ? CaptureDeviceReadinessState.error
              : stale
                  ? CaptureDeviceReadinessState.warning
                  : CaptureDeviceReadinessState.ready,
          detail: !belt.connected
              ? 'Respiration belt disconnected'
              : !belt.notificationReady
                  ? 'Respiration notifications unavailable'
                  : stale
                      ? 'No respiration data for more than 2 seconds'
                      : 'Respiration data receiving',
        ),
      );
    }
    final polar = _polarController;
    if ((polar != null && hasOfficialPolarInput) ||
        polar?.reconnecting == true) {
      final hrStale = polar!.bpm == null ||
          (polar.timeSinceHeartRate ?? const Duration(days: 1)) >=
              const Duration(seconds: 3);
      health.add(
        CaptureDeviceReadiness(
          id: 'polar',
          name: 'Polar H10',
          state: !polar.connected || polar.error != null
              ? CaptureDeviceReadinessState.error
              : hrStale
                  ? CaptureDeviceReadinessState.warning
                  : CaptureDeviceReadinessState.ready,
          detail: !polar.connected
              ? 'H10 disconnected; reconnecting'
              : polar.error ??
                  (hrStale
                      ? 'No recent heart-rate data'
                      : 'Heart rate and raw streams active'),
        ),
      );
    }
    if (_recordPhoneAudio) {
      final active = isAudioRecordingActive;
      health.add(
        CaptureDeviceReadiness(
          id: 'audio',
          name: appliedAudioInputSource?.label ?? 'Breath sound',
          state: active
              ? CaptureDeviceReadinessState.ready
              : CaptureDeviceReadinessState.error,
          detail: active ? 'Audio recording active' : 'Audio recording stopped',
        ),
      );
    }
    return health;
  }

  bool _isRecording = false;
  bool _hasSensorsConnected = false;
  String? _currentDirectory;
  DateTime? _recordingStart;

  bool get isRecording => _isRecording;
  bool get hasSensorsConnected => _hasSensorsConnected;
  String? get currentDirectory => _currentDirectory;
  DateTime? get recordingStart => _recordingStart;
  Duration? get sessionElapsed => _researchCapture == null
      ? null
      : Duration(microseconds: captureTelemetry.nowUs);
  ElasTechBleDiagnosticController? get elastechBleInput {
    // Only Android lazily creates the BLE controller; an explicitly injected
    // instance (main.dart, tests) is returned on every platform.
    if (_elastechBleInput == null && !Platform.isAndroid) return null;
    if (_elastechBleInput == null) {
      _elastechBleInput = ElasTechBleDiagnosticController();
      _ownsElasTechBleInput = true;
    }
    if (!_elastechListenerAttached) {
      _elastechBleInput!.addListener(_notifyListenersIfActive);
      _elastechListenerAttached = true;
    }
    return _elastechBleInput;
  }

  bool get isRecordingLocked =>
      _isRecording || _starting || _stopping || _preparing;
  String? get researchCaptureStatus => _researchCapture?.status;

  void _setDeviceReadiness(
    String id,
    CaptureDeviceReadinessState state,
    String detail, {
    String? name,
  }) {
    final index = _deviceReadiness.indexWhere((device) => device.id == id);
    if (index < 0) return;
    _deviceReadiness[index] = _deviceReadiness[index].copyWith(
      state: state,
      detail: detail,
      name: name,
    );
    _notifyListenersIfActive();
  }

  void _throwIfPreparationCancelled() {
    if (_preparationCancelRequested) {
      throw StateError('Recording preparation cancelled.');
    }
  }

  /// Prepares hardware without reserving a recording number or creating files.
  /// The countdown and the clinical checklist can therefore run in parallel.
  Future<void> prepareRecording({
    bool captureElasTechBle = false,
    bool replayDemo = false,
  }) async {
    if (_prepared && !_preparing) return;
    if (_isRecording || _starting || _stopping || _preparing || _disposed) {
      return;
    }
    if (!replayDemo && isParticipantChangePending) {
      throw StateError('Wait for the participant changes to finish.');
    }
    final visit = replayDemo ? null : _participants.activeVisit;
    if (!replayDemo && _participants.selectedProfile != null && visit == null) {
      throw StateError('Start or resume a visit for the selected participant.');
    }
    _preparing = true;
    _preparationCancelRequested = false;
    _preparedVisitId = visit?.id;
    _preparedRecordingId = visit?.nextRecordingId;
    final earables = _recorders.keys.where(EarableSdSession.supports).toList();
    _deviceReadiness = [
      for (var i = 0; i < earables.length; i++)
        CaptureDeviceReadiness(
          id: earables[i].deviceId,
          name: 'OpenEarable ${i + 1}',
          state: CaptureDeviceReadinessState.waiting,
          detail: 'Waiting for SD preparation',
        ),
      if (captureElasTechBle)
        const CaptureDeviceReadiness(
          id: 'elastech',
          name: 'ElasTech',
          state: CaptureDeviceReadinessState.waiting,
          detail: 'Waiting for respiration data',
        ),
      if (hasOfficialPolarInput)
        const CaptureDeviceReadiness(
          id: 'polar',
          name: 'Polar H10',
          state: CaptureDeviceReadinessState.waiting,
          detail: 'Waiting for heart-rate data',
        ),
      if (!replayDemo && isAudioInputEnabled)
        CaptureDeviceReadiness(
          id: 'audio',
          name: appliedAudioInputSource?.label ?? 'Breath sound',
          state: CaptureDeviceReadinessState.waiting,
          detail: 'Checking audio input',
        ),
    ];
    if (replayDemo) {
      _deviceReadiness = const [
        CaptureDeviceReadiness(
          id: 'demo',
          name: 'Demo replay',
          state: CaptureDeviceReadinessState.ready,
          detail: 'Synthetic data ready',
        ),
      ];
    }
    _notifyListenersIfActive();
    try {
      if (!replayDemo) {
        final sessionStamp = DateTime.now().toUtc().microsecondsSinceEpoch;
        _earableSdSession = EarableSdSession(
          sessionTag: '${visit?.nextRecordingId ?? 'session'}_${sessionStamp}_',
          onEvent: (event, details, device) {
            _researchCapture?.recordTimingEvent(event, details, device: device);
            _researchCapture?.updateConfiguration(
              'external_recordings',
              _earableSdSession?.metadata,
            );
            _notifyListenersIfActive();
          },
        );
        _sdSelections.clear();
        final providers = sensorConfigurationsForCapture?.call() ?? {};
        for (final wearable in earables) {
          final provider = providers[wearable.deviceId];
          if (provider != null) {
            _sdSelections[wearable.deviceId] = {
              for (final (configuration, value)
                  in provider.getSelectedConfigurations())
                configuration: value,
            };
          }
        }
        await Future.wait([
          _prepareEarableInputs(earables),
          if (captureElasTechBle) _prepareElasTechInput(),
          if (hasOfficialPolarInput) _preparePolarInput(),
          if (isAudioInputEnabled) _prepareAudioInput(),
        ]);
        _throwIfPreparationCancelled();
      }
      _prepared = true;
    } catch (error) {
      for (var i = 0; i < _deviceReadiness.length; i++) {
        final device = _deviceReadiness[i];
        if (device.state == CaptureDeviceReadinessState.preparing ||
            device.state == CaptureDeviceReadinessState.waiting) {
          _deviceReadiness[i] = device.copyWith(
            state: CaptureDeviceReadinessState.error,
            detail: _preparationCancelRequested
                ? 'Preparation cancelled'
                : error.toString(),
          );
        }
      }
      await _releasePreparedInputs();
      rethrow;
    } finally {
      _preparing = false;
      _notifyListenersIfActive();
    }
  }

  Future<void> _prepareEarableInputs(List<Wearable> earables) async {
    for (final wearable in earables) {
      _setDeviceReadiness(
        wearable.deviceId,
        CaptureDeviceReadinessState.preparing,
        'Preparing SD file and sensor configuration',
      );
    }
    if (earables.isNotEmpty) {
      await _earableSdSession!.prepare(earables, selections: _sdSelections);
      _throwIfPreparationCancelled();
    }
    // Clock preparation also applies to non-SD wearables recorded through BLE.
    await Future.wait([
      for (final wearable in _recorders.keys.toList())
        _prepareWearableClock(wearable, refresh: earables.contains(wearable)),
    ]);
    _throwIfPreparationCancelled();
    for (final wearable in earables) {
      _setDeviceReadiness(
        wearable.deviceId,
        CaptureDeviceReadinessState.ready,
        'SD file and clock ready',
      );
    }
  }

  Future<void> _prepareElasTechInput() async {
    _setDeviceReadiness(
      'elastech',
      CaptureDeviceReadinessState.preparing,
      'Checking respiration notifications',
    );
    final input = _elastechBleInput;
    final deadline = DateTime.now().add(const Duration(seconds: 6));
    while (DateTime.now().isBefore(deadline)) {
      _throwIfPreparationCancelled();
      final last = input?.lastNotification;
      final fresh = last != null &&
          DateTime.now().microsecondsSinceEpoch - last.hostUnixNs < 2000000;
      if (input?.connected == true &&
          input?.notificationReady == true &&
          fresh) {
        _setDeviceReadiness(
          'elastech',
          CaptureDeviceReadinessState.ready,
          'Respiration data ready',
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError(
      input?.error ?? 'ElasTech is not receiving fresh respiration data.',
    );
  }

  Future<void> _preparePolarInput() async {
    final polar = _polarController!;
    _setDeviceReadiness(
      'polar',
      CaptureDeviceReadinessState.preparing,
      'Checking heart rate and device clock',
    );
    await polar.setStartupWaveformPreview(true);
    final deadline = DateTime.now().add(const Duration(seconds: 26));
    while (DateTime.now().isBefore(deadline)) {
      _throwIfPreparationCancelled();
      final hrFresh = polar.bpm != null &&
          (polar.timeSinceHeartRate ?? const Duration(days: 1)) <
              const Duration(seconds: 3);
      final waveformsReady = !polar.recordWaveforms ||
          (polar.waveformPreview.latestEcg != null &&
              polar.waveformPreview.latestAcc != null);
      if (polar.connected &&
          polar.deviceTimeSet == true &&
          hrFresh &&
          waveformsReady &&
          polar.error == null) {
        _setDeviceReadiness(
          'polar',
          CaptureDeviceReadinessState.ready,
          'HR, ECG and ACC ready',
        );
        return;
      }
      if (polar.error != null && !polar.reconnecting) {
        throw StateError(polar.error!);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError(
      polar.error ?? 'Polar H10 data streams did not become ready in time.',
    );
  }

  Future<void> _prepareAudioInput() async {
    _setDeviceReadiness(
      'audio',
      CaptureDeviceReadinessState.preparing,
      'Checking selected audio input',
    );
    await refreshAudioInputSources();
    _throwIfPreparationCancelled();
    final source = appliedAudioInputSource;
    final available = source != null &&
        (source.isSystemDefault ||
            audioInputSources.isEmpty ||
            audioInputSources.any((candidate) => candidate.id == source.id));
    if (!available) {
      throw StateError('The selected audio input is no longer available.');
    }
    _setDeviceReadiness(
      'audio',
      CaptureDeviceReadinessState.ready,
      'Audio input ready',
    );
  }

  Future<void> cancelRecordingPreparation() async {
    if (!_preparing && !_prepared) return;
    _preparationCancelRequested = true;
    _notifyListenersIfActive();
    if (!_preparing && _prepared) {
      await _releasePreparedInputs();
      _notifyListenersIfActive();
    }
  }

  Future<void> _releasePreparedInputs() async {
    _prepared = false;
    _preparedVisitId = null;
    _preparedRecordingId = null;
    try {
      await _polarController?.setStartupWaveformPreview(false);
    } catch (error) {
      logger.w('Could not release prepared H10 streams', error: error);
    }
    for (final sync in _lockedDeviceClocks) {
      try {
        await sync.setTimeSyncWritesAllowed(true);
      } catch (error) {
        logger.w('Could not release prepared device clock', error: error);
      }
    }
    _lockedDeviceClocks.clear();
    _restoreSdSelections();
    _earableSdSession = null;
  }

  /// Adds a manual timestamp for a physical synchronization event.
  void markResearchSyncEvent() =>
      _researchCapture?.recordTimingEvent('sync_marker', {
        'kind': 'manual_annotation',
        'physical_onset_known': false,
        'note': 'Button receipt is not a calibrated stimulus onset',
      });

  List<AudioInputSource> get audioInputSources =>
      _supportedAudioInput?.sources ?? const [];
  AudioInputSource? get selectedAudioInputSource =>
      _supportedAudioInput?.selectedSource;
  AudioInputSource? get appliedAudioInputSource =>
      _supportedAudioInput?.appliedSource;
  bool get isAudioInputEnabled => _supportedAudioInput?.isEnabled ?? false;

  /// Whether the operator has chosen any audio input (intent), regardless of
  /// whether monitoring/recording is currently active.
  bool get isAudioInputSelected =>
      _supportedAudioInput?.selectedSource != null;

  /// Whether the selected (or applied) audio source is present in the latest
  /// platform source list. System default is always considered available.
  bool get isAudioInputSourceAvailable {
    final input = _supportedAudioInput;
    final source = input?.selectedSource ?? input?.appliedSource;
    if (source == null || source.isSystemDefault) return true;
    return input!.sources.any((candidate) => candidate.id == source.id);
  }
  bool get isAudioRecordingActive =>
      _supportedAudioInput?.isRecordingActive ?? false;
  bool get isAudioMonitoringActive =>
      _supportedAudioInput?.isMonitoringActive ?? false;
  bool get isAudioInputSelectionPending =>
      _supportedAudioInput?.hasPendingSelection ?? false;
  List<double> get waveformData =>
      _supportedAudioInput?.waveformData ?? const [];

  bool get _isAudioInputSupported =>
      _audioInputPlatform != null || !Platform.isMacOS;

  AudioInputController? get _supportedAudioInput {
    if (!_isAudioInputSupported) {
      return null;
    }
    return _audioInput ??= AudioInputController(
      platform: _audioInputPlatform ?? _IoAudioInputPlatform(),
    )..addListener(_notifyListenersIfActive);
  }

  int _microphoneConfigurationRevision = 0;
  int get microphoneConfigurationRevision => _microphoneConfigurationRevision;

  void notifyMicrophoneConfigurationChanged() {
    _bumpMicrophoneConfigurationRevision();
  }

  void _bumpMicrophoneConfigurationRevision() {
    _microphoneConfigurationRevision++;
    _notifyListenersIfActive();
  }

  /// Starts periodic microphone discovery while microphone settings UI exists.
  void startAudioInputSourceRefresh() {
    _supportedAudioInput?.startSourceRefresh();
  }

  /// Stops periodic microphone discovery when no UI needs it.
  void stopAudioInputSourceRefresh() {
    _audioInput?.stopSourceRefresh();
  }

  /// Refreshes the platform microphone list used by the virtual microphone row.
  Future<void> refreshAudioInputSources() async {
    await _supportedAudioInput?.refreshSources();
  }

  /// Selects the app-local microphone source used by local recordings.
  ///
  /// Passing `null` turns audio capture off while leaving wearable sensor
  /// configuration untouched.
  Future<void> selectAudioInputSource(AudioInputSource? source) async {
    await _supportedAudioInput?.selectSource(source);
  }

  /// Enables or disables audio capture without changing the remembered source.
  Future<void> setAudioInputEnabled(bool enabled) async {
    await _supportedAudioInput?.setEnabled(enabled);
  }

  Future<bool> startAudioMonitoring() async {
    return _supportedAudioInput?.startMonitoring() ?? false;
  }

  Future<void> stopAudioMonitoring() async {
    await _audioInput?.stopMonitoring();
  }

  /// Applies the pending microphone selection to the live monitoring stream.
  ///
  /// Selecting a source in the sensor configuration tab only changes local
  /// pending state. Calling this method mirrors the wearable profile apply
  /// flow by starting or stopping the actual microphone stream.
  Future<bool> applySelectedAudioInputSource() async {
    return _supportedAudioInput?.applySelectedSource() ?? false;
  }

  Future<void> startRecording(
    String dirname, {
    bool captureElasTechBle = false,
    bool replayDemo = false,
  }) async {
    if (_isRecording || _starting || _stopping || _preparing || _disposed) {
      return;
    }
    if (!replayDemo && isParticipantChangePending) {
      throw StateError('Wait for the participant changes to finish.');
    }
    if (!_prepared) {
      await prepareRecording(
        captureElasTechBle: captureElasTechBle,
        replayDemo: replayDemo,
      );
    }
    _starting = true;
    _closingTiming = false;
    _notifyListenersIfActive();
    try {
      if (replayDemo && captureElasTechBle) {
        throw StateError('Demo replay cannot include a physical BLE device.');
      }
      if (!replayDemo &&
          _polarController?.deviceId != null &&
          _recorders.keys
              .any((device) => device.name.toLowerCase().startsWith('polar'))) {
        throw StateError(
          'Disconnect the standard Bluetooth Polar connection before recording with the Polar H10 SDK.',
        );
      }
      isDemoSession = replayDemo;
      final participant = _researchParticipant;
      if (captureElasTechBle && !Platform.isAndroid) {
        throw UnsupportedError('ElasTech BLE capture requires Android.');
      }
      final visit = replayDemo ? null : _participants.activeVisit;
      if (!replayDemo &&
          _participants.selectedProfile != null &&
          visit == null) {
        throw StateError(
          'Start or resume a visit for the selected participant.',
        );
      }
      if (visit != null) {
        if (_preparedVisitId != visit.id ||
            _preparedRecordingId != visit.nextRecordingId) {
          throw StateError('The visit changed during recording preparation.');
        }
        // Reserve before writing any files so a partial recording can never
        // share its ID with a retry.
        await _writeParticipants(_participants.reserveRecording());
      }
      _recordPhoneAudio = !replayDemo && isAudioInputEnabled;
      _sessionIncludesBelt = !replayDemo && captureElasTechBle;
      _researchCapture = await ResearchCapture.start(
        dirname,
        _notifyListenersIfActive,
        captureElasTechBle: captureElasTechBle,
        bleInput: _elastechBleInput,
        telemetry: captureTelemetry,
        demo: replayDemo,
        metadata: replayDemo
            ? {
                'fixture': 'synthetic_dashboard_v1',
                'not_for_analysis': true,
                'preview_rate_hz': 20,
              }
            : {
                'wearables': await _captureDeviceMetadata(),
                'external_recordings': _earableSdSession?.metadata ?? [],
                'storage_policy': {
                  'openearable': 'earbud_sd_only',
                  'openearable_bluetooth':
                      'live_preview_and_clock_measurements_only',
                  'elastech_and_polar': 'phone_session_directory',
                  'phone_audio':
                      _recordPhoneAudio ? 'phone_session_directory' : 'off',
                  'sd_import_tool': 'tools/collect_sd_recordings.py',
                },
                'polar': _polarController?.metadata,
                'expected_inputs': [
                  if (captureElasTechBle)
                    {'key': 'elastech', 'label': 'ElasTech'},
                  if (hasOfficialPolarInput) ...[
                    {'key': 'polar:HR', 'label': 'H10 HR'},
                    if (_polarController!.recordWaveforms) ...[
                      {'key': 'polar:ECG', 'label': 'H10 ECG'},
                      {'key': 'polar:ACC', 'label': 'H10 ACC'},
                    ],
                  ],
                  for (final wearable in _recorders.keys)
                    if (wearable is! LabelWearable &&
                        !EarableSdSession.supports(wearable) &&
                        _recorders[wearable]!.isNotEmpty)
                      {
                        'key': 'wearable:${wearable.deviceId}',
                        'label': '${wearable.name} sensors',
                      },
                  if (_recordPhoneAudio) {'key': 'audio', 'label': 'Audio'},
                ],
                'audio_requested': {
                  'enabled': _recordPhoneAudio,
                  'coexists_with_earable_sd': usesEarableSdStorage,
                  'input_id': appliedAudioInputSource?.id,
                  'input_label': appliedAudioInputSource?.label,
                  'input_kind': appliedAudioInputSource?.kind.name,
                  'sample_rate_hz': 48000,
                  'channels': 1,
                  'independent_left_right_tracks': false,
                  'dsp_disabled': true,
                  'preferred_android_audio_source': 'unprocessed',
                },
                if (visit != null)
                  'participant': visit.participantMetadata
                else if (participant != null)
                  'participant': participant.toJson(),
                if (visit != null) 'visit': visit.visitMetadata,
                if (visit != null) 'recording': visit.nextRecordingMetadata,
              },
      );
      if (_disposed) throw StateError('Recorder has been disposed.');
      if (Platform.isAndroid && !replayDemo) {
        _audioRecordingPaths.clear();
        _audioTimingSubscription =
            const EventChannel('openwearables/audio_timing')
                .receiveBroadcastStream()
                .listen(
          (event) {
            if (event is Map) {
              final path = event['recording_path']?.toString();
              if (path != null && path.startsWith('$dirname/')) {
                _audioRecordingPaths.add(path);
              }
              _researchCapture
                  ?.observeAudioTiming(Map<String, dynamic>.from(event));
            }
          },
          onError: (Object error) {
            _researchCapture?.recordTimingEvent(
              'audio_timing_channel_error',
              {'error': error.toString()},
            );
          },
        );
        if (_polarController?.lastTimeSet case final timeSet?) {
          _researchCapture
              ?.observeExternal({...timeSet, 'before_session': true});
        }
        await _anchor('session_start');
        if (_disposed) throw StateError('Recorder has been disposed.');
        _clockAnchorTimer = Timer.periodic(
          const Duration(seconds: 30),
          (_) => _probeClocks(),
        );
      }
      if (Platform.isAndroid &&
          !replayDemo &&
          (captureElasTechBle ||
              _hasSensorsConnected ||
              hasOfficialPolarInput ||
              _recordPhoneAudio)) {
        _researchServiceActive = true;
        await _researchService.invokeMethod<void>('start').timeout(
              const Duration(seconds: 10),
            );
      }
      _currentDirectory = dirname;
      _recordingStart = captureTelemetry.clock.startedUtc.toLocal();
      if (replayDemo) {
        _isRecording = true;
        _demo =
            ResearchDemo((event) => _researchCapture?.observeExternal(event))
              ..start();
        return;
      }
      for (final wearable in _recorders.keys.toList()) {
        if (_recorders.containsKey(wearable)) {
          await _startRecorderForWearable(wearable, dirname);
        }
      }
      Future<void> startPhoneAudio() async {
        await _supportedAudioInput?.startRecording(dirname);
        if (!(_supportedAudioInput?.isRecordingActive ?? false)) {
          final label = appliedAudioInputSource?.label ?? 'selected microphone';
          captureTelemetry.reportError(
            'External audio failed to start ($label). Check USB receiver connection and microphone permission.',
          );
          _researchCapture?.recordTimingEvent(
            'audio_recording_start_failed',
            {
              'input_id': appliedAudioInputSource?.id,
              'input_label': appliedAudioInputSource?.label,
            },
            device: 'audio',
          );
          throw StateError('Audio input failed to start: $label');
        }
      }

      // Independent device commands share the host timeline, not a hardware trigger.
      await Future.wait([
        if (_recordPhoneAudio) startPhoneAudio(),
        if (_earableSdSession != null) _earableSdSession!.start(),
        if (_polarController != null) _polarController!.setRecording(true),
      ]);
      await _polarController?.setStartupWaveformPreview(false);
      _prepared = false;
      _isRecording = true;
      _notifyListenersIfActive();
      _researchCapture?.mark('recorders_started');
      _probeClocks();
    } catch (e, st) {
      _clockAnchorTimer?.cancel();
      _prepared = false;
      try {
        await _polarController?.setStartupWaveformPreview(false);
      } catch (error) {
        logger.w('Could not release startup waveform owner', error: error);
      }
      captureTelemetry.reportError('Recording startup failed: $e');
      logger.e('Failed to start recording: $e\n$st');
      _stopAllRecorderStreams();
      _recordingFilepathsBySensorIdentity.clear();
      _currentDirectory = null;
      _recordingStart = null;
      _isRecording = false;
      await _audioInput
          ?.stopRecording(turnOffMic: true)
          .catchError((Object error) {
        logger.w('Failed to stop audio after startup error', error: error);
        return <LocalRecorderDraftFile>[];
      });
      await _closeResearchCapture().catchError((Object error) {
        logger.w('Failed to close research capture', error: error);
      });
      rethrow;
    } finally {
      _starting = false;
      _notifyListenersIfActive();
    }
  }

  /// Stops active wearable and audio recording streams and finalizes files.
  Future<void> stopRecording(bool turnOffMic) async {
    if (_starting || _stopping) return;
    _stopping = true;
    _isRecording = false;
    _recordingStart = null;
    _currentDirectory = null;
    _recordingFilepathsBySensorIdentity.clear();
    _stopAllRecorderStreams();
    try {
      // Keep the event sink open until audio's final frame/route event arrives.
      try {
        await _audioInput?.stopRecording(turnOffMic: turnOffMic);
      } finally {
        await _closeResearchCapture();
      }
    } finally {
      _stopping = false;
      _notifyListenersIfActive();
    }
  }

  Future<void> _anchor(String label) async {
    if (!Platform.isAndroid || isDemoSession) return;
    await _researchCapture?.recordClockAnchor(label, () async {
      final anchor = await _hostClock
          .invokeMapMethod<String, dynamic>('anchor')
          .timeout(const Duration(seconds: 2));
      if (anchor == null) throw StateError('Android clock anchor is missing.');
      return anchor;
    });
  }

  /// Writes a timeline-aligned operator event mark (e.g. `cough`,
  /// `segment_start_recovery`) as a clock anchor row, so the event can be
  /// mapped onto every device's clock domain during offline analysis.
  Future<void> recordSessionMark(String markId) => _anchor('mark_$markId');

  Future<void> _prepareWearableClock(
    Wearable wearable, {
    bool refresh = false,
  }) async {
    final sync = wearable.getCapability<TimeSynchronizable>();
    if (sync == null || sync is! TimeSyncDiagnostics) return;
    final diagnostics = sync as TimeSyncDiagnostics;
    // Writes are serialized in the SDK. Failure prevents a falsely ready session.
    if (!_lockedDeviceClocks.contains(diagnostics)) {
      if (!_isRecording && (refresh || !sync.isTimeSynchronized)) {
        await sync.synchronizeTime();
      }
      _lockedDeviceClocks.add(diagnostics);
      await diagnostics.setTimeSyncWritesAllowed(false);
    }
  }

  void _probeClocks() {
    if (_timingProbe != null ||
        _researchCapture == null ||
        isDemoSession ||
        _closingTiming) {
      return;
    }
    final capture = _researchCapture!;
    _timingProbe = () async {
      await _anchor('probe_before');
      for (final wearable in _recorders.keys.toList()) {
        if (!identical(_researchCapture, capture) || _closingTiming) break;
        final sync = wearable.getCapability<TimeSynchronizable>();
        if (sync is! TimeSyncDiagnostics) continue;
        try {
          final result =
              await (sync as TimeSyncDiagnostics).measureTimeOffset();
          capture.recordWearableTimeMeasurement(
            wearable.deviceId,
            result.toJson(),
          );
        } catch (error) {
          capture.recordTimingEvent(
            'wearable_time_measurement_failed',
            {'error': error.toString()},
            device: wearable.deviceId,
          );
        }
      }
      await _anchor('probe_after');
    }()
        .whenComplete(() => _timingProbe = null);
  }

  Future<void> _closeResearchCapture() {
    return _closingResearchCapture ??= _finishResearchCapture().whenComplete(
      () => _closingResearchCapture = null,
    );
  }

  Future<void> _finishResearchCapture() async {
    _closingTiming = true;
    _clockAnchorTimer?.cancel();
    _clockAnchorTimer = null;
    _demo?.stop();
    _demo = null;
    final capture = _researchCapture;
    try {
      try {
        await Future.wait(_pendingWearableStarts.toList());
        _stopAllRecorderStreams();
        final sdErrors = await _earableSdSession?.stop() ?? <String>[];
        for (final error in sdErrors) {
          captureTelemetry.reportError(error);
        }
        capture?.updateConfiguration(
          'external_recordings',
          _earableSdSession?.metadata ?? [],
        );
        if (!isDemoSession) await _polarController?.setRecording(false);
        for (final sync in _lockedDeviceClocks) {
          try {
            await sync.cancelTimeSynchronization();
          } catch (error) {
            capture?.recordTimingEvent(
              'clock_probe_cancel_failed',
              {'error': error.toString()},
            );
          }
        }
        await _timingProbe;
        await _anchor('session_stop');
        capture?.updateConfiguration('polar', _polarController?.metadata);
        for (final path in _audioRecordingPaths) {
          try {
            final event =
                await const MethodChannel('openwearables/audio_timing_control')
                    .invokeMapMethod<String, dynamic>('snapshot', {
              'recording_path': path,
            }).timeout(const Duration(seconds: 2));
            if (event != null) capture?.observeAudioTiming(event);
          } catch (error) {
            capture?.recordTimingEvent(
              'audio_final_timing_unavailable',
              {'error': error.toString()},
            );
          }
        }
      } finally {
        await _audioTimingSubscription?.cancel();
        _audioTimingSubscription = null;
        _researchCapture = null;
        await capture?.close();
        captureTelemetry.finish();
      }
    } finally {
      for (final sync in _lockedDeviceClocks) {
        try {
          await sync.setTimeSyncWritesAllowed(true);
        } catch (error) {
          logger.w('Could not release device clock guard', error: error);
        }
      }
      _lockedDeviceClocks.clear();
      _restoreSdSelections();
      _earableSdSession = null;
      _recordPhoneAudio = false;
      _sessionIncludesBelt = false;
      if (_researchServiceActive) {
        _researchServiceActive = false;
        await _researchService.invokeMethod<void>('stop');
      }
    }
  }

  void _restoreSdSelections() {
    final providers = sensorConfigurationsForCapture?.call() ?? {};
    for (final entry in _sdSelections.entries) {
      final provider = providers[entry.key];
      if (provider == null) continue;
      for (final selected in entry.value.entries) {
        // Reconnection replaces configuration objects. Rebind to current
        // supported values without writing hardware or changing the rate.
        final current = provider
            .getSelectedConfigurations()
            .where(
              (item) =>
                  item.$1.name == selected.key.name &&
                  item.$1.values.contains(selected.value),
            )
            .firstOrNull;
        if (current != null) {
          provider.preserveSelectionForNextCapture(current.$1, selected.value);
        }
      }
    }
    _sdSelections.clear();
  }

  Future<List<Map<String, Object?>>> _captureDeviceMetadata() async {
    final devices = _recorders.keys.toList();
    return Future.wait(
      devices.map((device) async {
        String? side;
        String? firmware;
        try {
          if (device.hasCapability<StereoDevice>()) {
            side = (await device
                    .requireCapability<StereoDevice>()
                    .position
                    .timeout(const Duration(seconds: 2)))
                ?.name;
          }
          firmware = await device
              .getCapability<DeviceFirmwareVersion>()
              ?.readDeviceFirmwareVersion()
              .timeout(const Duration(seconds: 2));
        } catch (_) {/* Unknown metadata stays null; do not guess. */}
        return <String, Object?>{
          'device_id': device.deviceId,
          'name': device.name,
          'side': side,
          'firmware': firmware,
          'time_sync_reported_ready':
              device.getCapability<TimeSynchronizable>()?.isTimeSynchronized,
          'sensors': _recorders[device]
              ?.keys
              .map(
                (sensor) => {
                  'name': sensor.sensorName,
                  'axes': sensor.axisNames,
                  'units': sensor.axisUnits,
                  'timestamp_exponent': sensor.timestampExponent,
                },
              )
              .toList(),
        };
      }),
    );
  }

  /// Notifies listeners only while this provider is still mounted.
  void _notifyListenersIfActive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Recorder? getRecorder(Wearable wearable, Sensor sensor) {
    if (!_recorders.containsKey(wearable)) {
      return null;
    }
    return _recorders[wearable]?[sensor];
  }

  Map<Sensor, Recorder> getRecorders(Wearable wearable) {
    return _recorders[wearable] ?? {};
  }

  Future<void> addWearable(Wearable wearable) async {
    final Wearable? existing = _findWearableByDeviceId(wearable.deviceId);

    if (existing != null) {
      _disposeWearable(existing);
      _recorders.remove(existing);
    }

    _recorders[wearable] = {};

    wearable.addDisconnectListener(() {
      removeWearable(wearable);
    });

    if (wearable.hasCapability<SensorManager>()) {
      for (Sensor sensor
          in wearable.requireCapability<SensorManager>().sensors) {
        if (!_recorders[wearable]!.containsKey(sensor)) {
          _recorders[wearable]![sensor] = Recorder(columns: sensor.axisNames);
        }
      }
    }

    if (_isRecording && _currentDirectory != null) {
      final pending = _startRecorderForWearable(
        wearable,
        _currentDirectory!,
        resumed: true,
      ).catchError((Object error) {
        captureTelemetry
            .reportError('Could not resume ${wearable.name}: $error');
      });
      _pendingWearableStarts.add(pending);
      unawaited(
        pending.whenComplete(() => _pendingWearableStarts.remove(pending)),
      );
    }

    _updateConnected();
  }

  /// Reconciles recorder state with the current connected wearable set.
  ///
  /// This keeps recorder registration derived from the authoritative
  /// [WearablesProvider] connection state instead of relying on each caller to
  /// remember a second side effect.
  void synchronizeConnectedWearables(Iterable<Wearable> wearables) {
    final desiredById = <String, Wearable>{
      for (final wearable in wearables) wearable.deviceId: wearable,
    };

    _pendingSynchronization = _pendingSynchronization.then((_) async {
      if (_disposed) {
        return;
      }

      final existingById = <String, Wearable>{
        for (final wearable in _recorders.keys) wearable.deviceId: wearable,
      };

      for (final entry in existingById.entries) {
        if (!desiredById.containsKey(entry.key)) {
          removeWearable(entry.value);
        }
      }

      for (final entry in desiredById.entries) {
        final existing = existingById[entry.key];
        if (existing == null || !identical(existing, entry.value)) {
          await addWearable(entry.value);
        }
      }
    });
  }

  void removeWearable(Wearable wearable) {
    if (!identical(_findWearableByDeviceId(wearable.deviceId), wearable)) {
      return;
    }
    if (isRecordingLocked && !isDemoSession) {
      _earableSdSession?.disconnected(wearable.deviceId);
    }
    if (_isRecording && !isDemoSession) {
      // The platform-reported reason (e.g. GATT status / supervision timeout)
      // is the only evidence that survives for post-hoc drop analysis.
      final reason = wearable.lastDisconnectReason;
      _researchCapture?.recordTimingEvent(
        'wearable_disconnected',
        {'reason': reason ?? 'unreported'},
        device: wearable.deviceId,
      );
      captureTelemetry.reportError(
        EarableSdSession.supports(wearable)
            ? '${wearable.name}: Bluetooth preview disconnected'
                '${reason != null ? ' ($reason)' : ''}. '
                'SD may still be recording; reconnect before Stop.'
            : 'Device disconnected during recording: ${wearable.deviceId}'
                '${reason != null ? ' ($reason)' : ''}',
      );
    }
    _disposeWearable(wearable);
    _recorders.remove(wearable);
    _updateConnected();
  }

  void _updateConnected() {
    _hasSensorsConnected = _recorders.entries.any(
      (entry) => entry.key is! LabelWearable && entry.value.isNotEmpty,
    );
    logger.i('Has sensors connected: $_hasSensorsConnected');
    notifyListeners();
  }

  Wearable? _findWearableByDeviceId(String deviceId) {
    for (final wearable in _recorders.keys) {
      if (wearable.deviceId == deviceId) {
        return wearable;
      }
    }
    return null;
  }

  void _disposeWearable(Wearable wearable) {
    final recorderMap = _recorders[wearable];
    if (recorderMap == null) return;
    for (final recorder in recorderMap.values) {
      recorder.stop();
    }
  }

  Future<void> _startRecorderForWearable(
    Wearable wearable,
    String dirname, {
    bool resumed = false,
  }) async {
    final captureAtStart = _researchCapture;
    bool isCurrent() =>
        (_isRecording || _starting) &&
        !_closingTiming &&
        identical(_researchCapture, captureAtStart) &&
        _recorders[wearable] != null &&
        _currentDirectory == dirname;
    if (isDemoSession ||
        (_polarController?.deviceId != null &&
            wearable.name.toLowerCase().startsWith('polar'))) {
      return;
    }
    await _prepareWearableClock(wearable);
    if (!isCurrent()) return;
    _researchCapture?.beginWearableSegment(
      wearable.deviceId,
      reason: resumed ? 'reconnected' : 'recording_start',
    );
    final sync = wearable.getCapability<TimeSynchronizable>();
    final diagnostic =
        sync is TimeSyncDiagnostics ? sync as TimeSyncDiagnostics : null;
    if (resumed && diagnostic != null) {
      try {
        final measurement = await diagnostic.measureTimeOffset();
        if (!isCurrent()) return;
        _researchCapture?.recordWearableTimeMeasurement(
          wearable.deviceId,
          measurement.toJson(),
        );
      } catch (error) {
        if (!isCurrent()) return;
        _researchCapture?.recordTimingEvent(
          'wearable_time_measurement_failed',
          {'error': error.toString()},
          device: wearable.deviceId,
        );
      }
      if (!isCurrent()) {
        return;
      }
    }
    if (diagnostic?.lastTimeSyncMeasurement != null) {
      _researchCapture?.recordWearableTimeMeasurement(
        wearable.deviceId,
        diagnostic!.lastTimeSyncMeasurement!.toJson(),
      );
    }
    if (EarableSdSession.supports(wearable)) {
      if (resumed) await _earableSdSession?.reattach(wearable);
      // Live Data owns its own subscription. Never duplicate SD data in phone
      // CSVs (including research_observations.csv) or create empty sensor CSVs.
      return;
    }
    for (Sensor sensor in _recorders[wearable]!.keys) {
      Recorder? recorder = _recorders[wearable]?[sensor];
      if (recorder == null) continue;

      final sensorIdentity = _sensorRecordingIdentity(
        wearable: wearable,
        sensor: sensor,
      );
      final existingFilepath =
          _recordingFilepathsBySensorIdentity[sensorIdentity];
      final append = resumed && existingFilepath != null;
      final filepath = existingFilepath ??
          await _createRecordingFilepath(
            wearable: wearable,
            sensor: sensor,
            dirname: dirname,
          );
      if (!isCurrent()) return;
      _recordingFilepathsBySensorIdentity[sensorIdentity] = filepath;

      final capture = _researchCapture;
      final stream = SensorStreams.shared(wearable: wearable, sensor: sensor);
      File file = await recorder.start(
        filepath: filepath,
        inputStream: capture != null
            ? stream.map(
                (value) =>
                    capture.observeSensor(wearable.deviceId, sensor, value),
              )
            : stream,
        append: append,
      );

      logger.i(
        '${resumed ? 'Resumed' : 'Started'} recording for '
        '${wearable.name} - ${sensor.sensorName} to ${file.path}',
      );
    }
  }

  /// Builds a stable per-device/per-sensor identity for the current session.
  ///
  /// Reconnects replace the [Wearable] and [Sensor] object instances, so file
  /// reuse must be keyed by semantic sensor identity instead of object
  /// identity.
  String _sensorRecordingIdentity({
    required Wearable wearable,
    required Sensor sensor,
  }) {
    final axisNames = sensor.axisNames.join(',');
    final axisUnits = sensor.axisUnits.join(',');
    return '${wearable.deviceId}|${sensor.runtimeType}|${sensor.sensorName}|$axisNames|$axisUnits';
  }

  /// Resolves a new file path for a sensor without overwriting prior exports.
  Future<String> _createRecordingFilepath({
    required Wearable wearable,
    required Sensor sensor,
    required String dirname,
  }) async {
    final base = await _recordingFilenameStem(
      wearable: wearable,
      sensor: sensor,
    );
    var name = base;
    var counter = 1;

    while (await File('$dirname/$name.csv').exists()) {
      name = '${base}_$counter';
      counter++;
    }

    return '$dirname/$name.csv';
  }

  /// Builds the exported filename stem for a wearable sensor recording.
  ///
  /// Stereo-capable devices include their side marker so left/right files stay
  /// distinguishable in shared recording folders.
  Future<String> _recordingFilenameStem({
    required Wearable wearable,
    required Sensor sensor,
  }) async {
    if (!wearable.hasCapability<StereoDevice>()) {
      return '${wearable.name}_${sensor.sensorName}';
    }
    final stereoPositionLabel = await _stereoPositionLabel(
      wearable.requireCapability<StereoDevice>(),
    );
    if (stereoPositionLabel != null) {
      return '${wearable.name}-$stereoPositionLabel-${sensor.sensorName}';
    }
    return '${wearable.name}_${sensor.sensorName}';
  }

  /// Returns the short stereo side label used in exported filenames.
  Future<String?> _stereoPositionLabel(StereoDevice wearable) async {
    final position = await wearable.position;
    return switch (position) {
      DevicePosition.left => 'L',
      DevicePosition.right => 'R',
      _ => null,
    };
  }

  void _stopAllRecorderStreams() {
    for (Wearable wearable in _recorders.keys) {
      for (Sensor sensor in _recorders[wearable]!.keys) {
        final recorder = _recorders[wearable]?[sensor];
        if (recorder == null) {
          continue;
        }
        recorder.stop();
        logger.i(
          'Stopped recording for ${wearable.name} - ${sensor.sensorName}',
        );
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clockAnchorTimer?.cancel();
    _polarController?.removeListener(_notifyListenersIfActive);
    _elastechBleInput?.removeListener(_notifyListenersIfActive);
    unawaited(
      _closeResearchCapture().catchError((Object error) {
        logger.w('Failed to close research capture', error: error);
      }).whenComplete(() {
        _polarController?.dispose();
        if (_ownsElasTechBleInput) _elastechBleInput?.dispose();
        captureTelemetry.dispose();
      }),
    );
    _audioInput?.removeListener(_notifyListenersIfActive);
    _audioInput?.dispose();
    for (final wearable in _recorders.keys.toList()) {
      _disposeWearable(wearable);
    }
    _recordingFilepathsBySensorIdentity.clear();
    _recorders.clear();
    super.dispose();
  }
}

class _IoAudioInputPlatform implements AudioInputPlatform {
  static const _recordingService =
      MethodChannel('edu.kit.teco.openWearable/audio_recording');
  bool _recordingServiceActive = false;
  final AudioRecorder _audioRecorder = AudioRecorder();
  StreamSubscription<Amplitude>? _amplitudeSub;
  List<InputDevice> _availableInputDevices = const [];
  String? _streamingPath;
  String? _currentAudioPath;
  bool _isMonitoringActive = false;
  bool _isRecordingActive = false;

  @override
  Future<List<AudioInputSource>> listAudioInputSources() async {
    final devices = await _audioRecorder.listInputDevices();
    final uniqueDevices = <InputDevice>[];
    final seenDeviceIds = <String>{};
    for (final device in devices) {
      if (seenDeviceIds.add(device.id)) {
        uniqueDevices.add(device);
      }
    }
    _availableInputDevices = uniqueDevices;
    return [
      AudioInputSource.systemDefault,
      ...uniqueDevices.map(
        (device) => AudioInputSource(
          id: device.id,
          label: device.label,
          kind: classifyAudioInputSource(id: device.id, label: device.label),
        ),
      ),
    ];
  }

  Future<AndroidAudioSource> _startRecorderWithRawAudioFallback({
    required InputDevice? device,
    required AudioInputSource source,
    required String path,
  }) async {
    final manageBluetooth = source.kind == AudioInputSourceKind.bluetooth;
    RecordConfig buildConfig(AndroidAudioSource androidAudioSource) =>
        RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 48000,
          bitRate: 768000,
          numChannels: 1,
          device: device,
          autoGain: false,
          echoCancel: false,
          noiseSuppress: false,
          androidConfig: AndroidRecordConfig(
            audioSource: androidAudioSource,
            manageBluetooth: manageBluetooth,
          ),
          // Android capture must coexist with music without competing for focus.
          audioInterruption: Platform.isAndroid
              ? AudioInterruptionMode.none
              : AudioInterruptionMode.pause,
        );

    if (!Platform.isAndroid) {
      await _audioRecorder.start(
        buildConfig(AndroidAudioSource.defaultSource),
        path: path,
      );
      return AndroidAudioSource.defaultSource;
    }

    try {
      await _audioRecorder.start(
        buildConfig(AndroidAudioSource.unprocessed),
        path: path,
      );
      return AndroidAudioSource.unprocessed;
    } catch (e) {
      logger.w(
        'AndroidAudioSource.unprocessed failed for ${source.label}; falling back to mic: $e',
      );
      await _audioRecorder.start(
        buildConfig(AndroidAudioSource.mic),
        path: path,
      );
      return AndroidAudioSource.mic;
    }
  }

  @override
  Future<bool> startMonitoring(
    AudioInputSource source,
    ValueChanged<double> onLevel,
  ) async {
    if (_isMonitoringActive) {
      return true;
    }
    try {
      final selectedDevice = await _inputDeviceForSource(source);
      if (selectedDevice == _UnavailableInputDevice.instance) {
        logger.w("Selected audio input is unavailable: ${source.label}");
        return false;
      }
      if (!await _audioRecorder.hasPermission()) {
        logger.w("No microphone permission for monitoring");
        return false;
      }
      const encoder = AudioEncoder.wav;
      if (!await _audioRecorder.isEncoderSupported(encoder)) {
        logger.w("WAV encoder not supported");
        return false;
      }

      final tempDir = await getTemporaryDirectory();
      _streamingPath =
          '${tempDir.path}/audio_monitor_${DateTime.now().millisecondsSinceEpoch}.wav';
      final audioSource = await _startRecorderWithRawAudioFallback(
        device: selectedDevice,
        source: source,
        path: _streamingPath!,
      );
      _isMonitoringActive = true;
      _listenToAmplitude(onLevel);
      logger.i(
        "Audio monitoring started with input: ${source.label} (source=${audioSource.name})",
      );
      return true;
    } catch (e) {
      logger.e("Failed to start audio monitoring: $e");
      _isMonitoringActive = false;
      _streamingPath = null;
      return false;
    }
  }

  @override
  Future<void> stopMonitoring() async {
    if (!_isMonitoringActive) {
      return;
    }
    try {
      await _audioRecorder.stop();
      await _amplitudeSub?.cancel();
      _amplitudeSub = null;
      _isMonitoringActive = false;
      await _deleteStreamingFile();
      logger.i("Audio monitoring stopped");
    } catch (e) {
      logger.e("Error stopping audio monitoring: $e");
    }
  }

  @override
  Future<bool> startRecording(
    AudioInputSource source,
    String recordingFolderPath,
    ValueChanged<double> onLevel,
  ) async {
    try {
      final selectedDevice = await _inputDeviceForSource(source);
      if (selectedDevice == _UnavailableInputDevice.instance) {
        logger.w(
          "Selected audio input is unavailable, skipping audio recording: ${source.label}",
        );
        return false;
      }
      if (!await _audioRecorder.hasPermission()) {
        logger.w("No microphone permission for recording");
        return false;
      }
      const encoder = AudioEncoder.wav;
      if (!await _audioRecorder.isEncoderSupported(encoder)) {
        logger.w("WAV encoder not supported");
        return false;
      }
      final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-');
      final audioPath = '$recordingFolderPath/audio_$timestamp.wav';
      if (Platform.isAndroid) {
        await _recordingService.invokeMethod<void>('start');
        _recordingServiceActive = true;
      }
      final audioSource = await _startRecorderWithRawAudioFallback(
        device: selectedDevice,
        source: source,
        path: audioPath,
      );
      _currentAudioPath = audioPath;
      _isRecordingActive = true;
      _listenToAmplitude(onLevel);
      logger.i(
        "Audio recording started: $_currentAudioPath (source=${audioSource.name})",
      );
      return true;
    } catch (e) {
      logger.e("Failed to start audio recording: $e");
      _isRecordingActive = false;
      await _stopRecordingService();
      return false;
    }
  }

  @override
  Future<List<LocalRecorderDraftFile>> stopRecording() async {
    if (!_isRecordingActive) {
      return const [];
    }
    try {
      final path = await _audioRecorder.stop();
      await _amplitudeSub?.cancel();
      _amplitudeSub = null;
      _isRecordingActive = false;
      logger.i("Audio recording saved to: $path");
      _currentAudioPath = null;
    } catch (e) {
      logger.e("Error stopping audio recording: $e");
    } finally {
      await _stopRecordingService();
    }
    return const [];
  }

  Future<void> _stopRecordingService() async {
    if (!_recordingServiceActive) {
      return;
    }
    try {
      await _recordingService.invokeMethod<void>('stop');
    } finally {
      _recordingServiceActive = false;
    }
  }

  Future<InputDevice?> _inputDeviceForSource(AudioInputSource source) async {
    if (source.isSystemDefault) {
      return null;
    }
    InputDevice? match() {
      for (final device in _availableInputDevices) {
        if (device.id == source.id) {
          return device;
        }
      }
      return null;
    }

    if (_availableInputDevices.isEmpty) {
      await listAudioInputSources();
    }
    final existing = match();
    if (existing != null) {
      return existing;
    }
    // Refresh once in case a USB receiver was unplugged and re-plugged.
    await listAudioInputSources();
    return match() ?? _UnavailableInputDevice.instance;
  }

  void _listenToAmplitude(ValueChanged<double> onLevel) {
    unawaited(_amplitudeSub?.cancel());
    _amplitudeSub = _audioRecorder
        .onAmplitudeChanged(const Duration(milliseconds: 100))
        .listen((amp) => onLevel(_normalizeAmplitude(amp)));
  }

  double _normalizeAmplitude(Amplitude amplitude) {
    return ((amplitude.current + 50) / 50).clamp(0.0, 1.0);
  }

  Future<void> _deleteStreamingFile() async {
    final streamingPath = _streamingPath;
    if (streamingPath == null) {
      return;
    }
    _streamingPath = null;
    try {
      final file = File(streamingPath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      logger.w("Failed to delete temporary audio monitoring file: $e");
    }
  }

  @override
  Future<void> dispose() async {
    await _amplitudeSub?.cancel();
    _amplitudeSub = null;
    try {
      await _audioRecorder.stop();
      await _deleteStreamingFile();
    } catch (e) {
      logger.e("Error stopping audio in dispose: $e");
    } finally {
      await _stopRecordingService();
      await _audioRecorder.dispose();
    }
  }
}

class _UnavailableInputDevice extends InputDevice {
  static const _UnavailableInputDevice instance = _UnavailableInputDevice._();

  const _UnavailableInputDevice._()
      : super(id: '__unavailable_input_device__', label: 'Unavailable');
}
