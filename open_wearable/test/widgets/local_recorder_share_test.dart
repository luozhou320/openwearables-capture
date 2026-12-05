import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:open_wearable/models/logger.dart';
import 'package:open_wearable/models/research_capture.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_file_actions_io.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Directory session;
  late Directory cache;
  late List<Map<Object?, Object?>> shares;

  LocalRecorderRecordingFile entry(String name) => LocalRecorderRecordingFile(
        path: '${session.path}/$name',
        name: name,
        sizeBytes: 0,
        updatedAt: DateTime(2026),
        mimeType: name.endsWith('.csv') ? 'text/csv' : 'application/json',
      );

  // Deliberately stale UI snapshot: the data file is absent from this list.
  LocalRecorderRecordingFolder folder() => LocalRecorderRecordingFolder(
        path: session.path,
        name: 'OpenWearables_Recording_test',
        updatedAt: DateTime(2026),
        files: [entry('session.json')],
      );

  Future<Map<String, List<int>>> unpackLastShare() async {
    final share = shares.last;
    expect(share['mimeTypes'], ['application/zip']);
    final paths = share['paths'] as List;
    expect(paths, hasLength(1));
    expect(paths.single, endsWith('/OpenWearables_Recording_test.zip'));
    final zip = File(paths.single as String);
    expect(zip.path.startsWith(cache.path), isTrue);
    final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
    return {
      for (final file in archive.files.where((file) => file.isFile))
        file.name: file.readBytes()!,
    };
  }

  setUpAll(() => initLogger(Logger()));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording_share_test_');
    session =
        await Directory('${root.path}/OpenWearables_Recording_test').create();
    cache = await Directory('${root.path}/cache').create();
    shares = [];
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      expect(call.method, 'getTemporaryDirectory');
      return cache.path;
    });
    messenger.setMockMethodCallHandler(shareChannel, (call) async {
      expect(call.method, 'share');
      shares.add(Map<Object?, Object?>.from(call.arguments as Map));
      return 'test.receiver';
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(shareChannel, null);
    messenger.setMockMethodCallHandler(pathChannel, null);
    await root.delete(recursive: true);
  });

  test('folder share sends one ZIP with all current files, despite stale UI',
      () async {
    final contents = <String, List<int>>{
      'session.json': utf8.encode('{"schema_version":1,"state":"completed"}'),
      'research_observations.csv': utf8.encode(
        'elapsed_us,event,stretch_raw\n1000,elastech_frame,8430\n',
      ),
      'left/mic.pcm': [0, 255, 128, 0, 1, 0],
    };
    for (final file in contents.entries) {
      await File('${session.path}/${file.key}').create(recursive: true);
      await File('${session.path}/${file.key}').writeAsBytes(file.value);
    }
    await File('${session.path}/session.json.tmp').writeAsString('unfinished');
    await File('${root.path}/unrelated.csv').writeAsString('other session');

    await localRecorderShareFolder(folder());

    final exported = await unpackLastShare();
    expect(exported.keys, unorderedEquals(contents.keys));
    for (final file in contents.entries) {
      expect(exported[file.key], file.value);
      expect(
        await File('${session.path}/${file.key}').readAsBytes(),
        file.value,
      );
    }
    expect(
      await session.list().where((file) => file.path.endsWith('.zip')).length,
      0,
    );

    final firstArchive = shares.single['paths'] as List;
    await File('${session.path}/research_observations.csv')
        .writeAsString('updated data\n');
    await localRecorderShareFolder(folder());
    expect((shares.last['paths'] as List).single, isNot(firstArchive.single));
    expect(
      utf8.decode((await unpackLastShare())['research_observations.csv']!),
      'updated data\n',
    );
    expect(await File(firstArchive.single as String).exists(), isTrue);
  });

  test('empty recording fails before launching the share sheet', () async {
    await expectLater(localRecorderShareFolder(folder()), throwsStateError);
    expect(shares, isEmpty);
  });

  test('missing research CSV is reported instead of sharing metadata alone',
      () async {
    await File('${session.path}/session.json')
        .writeAsString('{"schema_version":1,"state":"completed"}');
    await expectLater(
      localRecorderShareFolder(folder()),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('research_observations.csv'),
        ),
      ),
    );
    expect(shares, isEmpty);
  });

  test('completed capture exports its finalized CSV and manifest together',
      () async {
    final capture = await ResearchCapture.start(
      session.path,
      () {},
      captureElasTechBle: false,
    );
    capture.mark('sync_marker');
    await capture.close();

    final completedFolder = folder()
      ..files.add(entry('research_observations.csv'));
    await localRecorderShareFolder(completedFolder);

    final exported = await unpackLastShare();
    final manifest = jsonDecode(utf8.decode(exported['session.json']!)) as Map;
    expect(manifest['state'], 'completed');
    final csv = utf8.decode(exported['research_observations.csv']!);
    expect(csv, contains('sync_marker'));
    expect(csv, contains('session_stop'));
    expect(exported.keys, unorderedEquals(manifest['files'] as List));
  });

  test('individual file sharing still sends the original CSV', () async {
    final file = entry('research_observations.csv');
    await File(file.path).writeAsString('individual data\n');
    await localRecorderShareFile(file);
    expect(shares.single['paths'], [file.path]);
    expect(shares.single['mimeTypes'], ['text/csv']);
  });

  test('legacy recordings without a research manifest can still be shared',
      () async {
    await File('${session.path}/imu.csv').writeAsString('time,x,y,z\n');
    await localRecorderShareFolder(folder());
    final exported = await unpackLastShare();
    expect(exported.keys, ['imu.csv']);
    expect(utf8.decode(exported['imu.csv']!), 'time,x,y,z\n');
  });
}
