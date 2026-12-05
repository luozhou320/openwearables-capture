import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as path;

/// Packages the current on-disk recording into a single shareable ZIP.
///
/// Reads files afresh instead of trusting the UI's cached folder listing. Work
/// runs off the UI isolate and streams files into a unique cache directory.
/// Source files remain untouched. Failed archives are removed; successful ones
/// remain in the app cache so a receiving app can finish reading them.
Future<File> createRecordingArchive(
  String recordingPath,
  String cachePath,
) async {
  final result = await Isolate.run(
    () => _writeRecordingArchive(recordingPath, cachePath),
  );
  return File(result);
}

Future<String> _writeRecordingArchive(
  String recordingPath,
  String cachePath,
) async {
  final source = Directory(recordingPath);
  final files = await source
      .list(recursive: true, followLinks: false)
      .where((entry) => entry is File && !entry.path.endsWith('.tmp'))
      .cast<File>()
      .toList();
  if (files.isEmpty) {
    throw StateError('This recording contains no files to share.');
  }
  files.sort((a, b) => a.path.compareTo(b.path));

  final manifestFile = File(path.join(recordingPath, 'session.json'));
  if (await manifestFile.exists()) {
    final manifest = jsonDecode(await manifestFile.readAsString());
    if (manifest is Map && manifest['schema_version'] == 1) {
      final names = files
          .map((file) => path.relative(file.path, from: recordingPath))
          .toSet();
      final expected = <String>{
        'research_observations.csv',
        ...?((manifest['files'] as List?)?.whereType<String>()),
      };
      final missing = expected.difference(names);
      if (missing.isNotEmpty) {
        throw StateError(
          'Recording files are missing: ${missing.join(', ')}. '
          'The recording was not shared. Individual files can still be shared.',
        );
      }
    }
  }

  final exports = await Directory(path.join(cachePath, 'recording_exports'))
      .create(recursive: true);
  final destination = await exports.createTemp('share_');
  final archivePath = path.join(
    destination.path,
    '${path.basename(path.normalize(recordingPath))}.zip',
  );
  try {
    final encoder = ZipFileEncoder();
    encoder.create(archivePath, level: ZipFileEncoder.gzip);
    try {
      for (final file in files) {
        final relative = path.relative(file.path, from: recordingPath);
        await encoder.addFile(file, relative);
      }
    } finally {
      await encoder.close();
    }
    return archivePath;
  } catch (_) {
    await destination.delete(recursive: true);
    rethrow;
  }
}
