import 'package:flutter_test/flutter_test.dart';
import 'package:open_wearable/models/audio_input_source.dart';
import 'package:open_wearable/models/elastech_ble_diagnostic.dart';
import 'package:open_wearable/models/startup_connection_restore.dart';
import 'package:open_wearable/view_models/audio_input_controller.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAudioInputPlatform implements AudioInputPlatform {
  List<AudioInputSource> sources = const [AudioInputSource.systemDefault];

  @override
  Future<List<AudioInputSource>> listAudioInputSources() async => sources;

  @override
  Future<bool> startMonitoring(
    AudioInputSource source,
    void Function(double) onLevel,
  ) async =>
      true;

  @override
  Future<void> stopMonitoring() async {}

  @override
  Future<bool> startRecording(
    AudioInputSource source,
    String recordingFolderPath,
    void Function(double) onLevel,
  ) async =>
      true;

  @override
  Future<List<LocalRecorderDraftFile>> stopRecording() async => const [];

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const djiSource = AudioInputSource(
    id: 'usb-dji-mic',
    label: 'USB-Audio - Wireless Mic',
    kind: AudioInputSourceKind.external,
  );

  ({SensorRecorderProvider recorder, ElasTechBleDiagnosticController belt})
      buildRig() {
    final belt = ElasTechBleDiagnosticController();
    final recorder = SensorRecorderProvider(
      elastechBleInput: belt,
      audioInputPlatform: _FakeAudioInputPlatform(),
    );
    return (recorder: recorder, belt: belt);
  }

  Future<void> flush() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  test('restore brings back Polar, ElasTech and the audio input', () async {
    SharedPreferences.setMockInitialValues({
      StartupConnectionRestore.polarDeviceKey: 'AA:BB:CC',
      StartupConnectionRestore.beltConnectedKey: true,
      StartupConnectionRestore.audioEnabledKey: true,
      StartupConnectionRestore.audioSourceIdKey: djiSource.id,
      StartupConnectionRestore.audioSourceLabelKey: djiSource.label,
    });
    final prefs = await SharedPreferences.getInstance();
    final rig = buildRig();
    final recorder = rig.recorder;
    addTearDown(recorder.dispose);

    final calls = <String>[];
    AudioInputSource? selected;
    final restore = StartupConnectionRestore(
      preferences: prefs,
      polarConnect: (id) async => calls.add('polar:$id'),
      beltConnect: () async => calls.add('belt'),
      audioSetEnabled: (enabled) async => calls.add('audioEnabled:$enabled'),
      audioSelectSource: (source) async {
        calls.add('audioSelect');
        selected = source;
      },
      audioApplySource: () async {
        calls.add('audioApply');
        return true;
      },
    );
    await restore.attach(recorder, belt: rig.belt);
    await flush();

    expect(calls, containsAllInOrder([
      'polar:AA:BB:CC',
      'belt',
      'audioEnabled:true',
      'audioSelect',
      'audioApply',
    ]),);
    // The remembered source is reconstructed so the wall can flag it missing.
    expect(selected?.id, djiSource.id);
    expect(selected?.label, djiSource.label);
    restore.dispose();
  });

  test('restore is a no-op without saved state', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final rig = buildRig();
    final recorder = rig.recorder;
    addTearDown(recorder.dispose);

    final calls = <String>[];
    final restore = StartupConnectionRestore(
      preferences: prefs,
      polarConnect: (id) async => calls.add('polar'),
      beltConnect: () async => calls.add('belt'),
      audioSetEnabled: (enabled) async => calls.add('audio'),
    );
    await restore.attach(recorder, belt: rig.belt);
    await flush();

    expect(calls, isEmpty);
    restore.dispose();
  });

  test('restore skips inputs that are already connected', () async {
    SharedPreferences.setMockInitialValues({
      StartupConnectionRestore.polarDeviceKey: 'AA:BB:CC',
      StartupConnectionRestore.beltConnectedKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    final rig = buildRig();
    final recorder = rig.recorder;
    addTearDown(recorder.dispose);
    recorder.polarSdk.acceptEvent({
      'event': 'connected',
      'device': 'AA:BB:CC',
      'connection_segment': 1,
    });

    final calls = <String>[];
    final restore = StartupConnectionRestore(
      preferences: prefs,
      polarConnect: (id) async => calls.add('polar'),
      beltConnect: () async => calls.add('belt'),
    );
    await restore.attach(recorder, belt: rig.belt);
    await flush();

    expect(calls, isNot(contains('polar')));
    restore.dispose();
  });

  test('successful connections are persisted for the next launch', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final rig = buildRig();
    final recorder = rig.recorder;
    addTearDown(recorder.dispose);

    final restore = StartupConnectionRestore(preferences: prefs);
    await restore.attach(recorder, belt: rig.belt);

    recorder.polarSdk.acceptEvent({
      'event': 'connected',
      'device': 'TEST-H10',
      'connection_segment': 1,
    });
    rig.belt.acceptEvent({
      'event': 'connecting',
      'connection_segment': 1,
      'device': 'TEST-BELT',
    });
    rig.belt.acceptEvent({
      'event': 'connection_state',
      'connection_segment': 1,
      'state': 2,
    });
    await recorder.selectAudioInputSource(djiSource);
    await flush();

    expect(prefs.getString(StartupConnectionRestore.polarDeviceKey),
        'TEST-H10',);
    expect(prefs.getBool(StartupConnectionRestore.beltConnectedKey), isTrue);
    expect(prefs.getBool(StartupConnectionRestore.audioEnabledKey), isTrue);
    expect(prefs.getString(StartupConnectionRestore.audioSourceIdKey),
        djiSource.id,);
    expect(prefs.getString(StartupConnectionRestore.audioSourceLabelKey),
        djiSource.label,);

    // Turning audio off is remembered as off.
    await recorder.selectAudioInputSource(null);
    await flush();
    expect(prefs.getBool(StartupConnectionRestore.audioEnabledKey), isFalse);
    restore.dispose();
  });

  test('restoring audio does not clobber the remembered source first',
      () async {
    // Regression: enabling audio selects the system default and notifies
    // listeners; the snapshot listener must not persist that transient
    // default over the remembered USB source before it is read.
    SharedPreferences.setMockInitialValues({
      StartupConnectionRestore.audioEnabledKey: true,
      StartupConnectionRestore.audioSourceIdKey: djiSource.id,
      StartupConnectionRestore.audioSourceLabelKey: djiSource.label,
    });
    final prefs = await SharedPreferences.getInstance();
    final belt = ElasTechBleDiagnosticController();
    final recorder = SensorRecorderProvider(
      elastechBleInput: belt,
      audioInputPlatform: _FakeAudioInputPlatform(), // USB not enumerated yet
    );
    addTearDown(recorder.dispose);

    final restore = StartupConnectionRestore(preferences: prefs);
    await restore.attach(recorder, belt: belt);
    await flush();

    expect(recorder.selectedAudioInputSource?.id, djiSource.id);
    expect(
      prefs.getString(StartupConnectionRestore.audioSourceIdKey),
      djiSource.id,
    );
    // The wall can flag the remembered source as missing until it shows up.
    expect(recorder.isAudioInputSourceAvailable, isFalse);
    restore.dispose();
  });

  test('audio source availability reflects the platform list', () async {
    SharedPreferences.setMockInitialValues({});
    final platform = _FakeAudioInputPlatform();
    final recorder = SensorRecorderProvider(
      elastechBleInput: ElasTechBleDiagnosticController(),
      audioInputPlatform: platform,
    );
    addTearDown(recorder.dispose);

    await recorder.selectAudioInputSource(djiSource);
    await recorder.refreshAudioInputSources();
    expect(recorder.isAudioInputSelected, isTrue);
    expect(recorder.isAudioInputSourceAvailable, isFalse);

    platform.sources = const [AudioInputSource.systemDefault, djiSource];
    await recorder.refreshAudioInputSources();
    expect(recorder.isAudioInputSourceAvailable, isTrue);
  });
}
