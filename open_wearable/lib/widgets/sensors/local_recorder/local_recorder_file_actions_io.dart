import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'local_recorder_archive_io.dart';
import 'local_recorder_models.dart';

Future<void> localRecorderShareFile(LocalRecorderRecordingFile file) async {
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(file.path, mimeType: file.mimeType)],
      subject: 'OpenWearables Recording File',
    ),
  );
}

/// Shares the entire recording as one ZIP, including data and session metadata.
/// Some receiving apps accept only one attachment from a multi-file share.
Future<void> localRecorderShareFolder(
  LocalRecorderRecordingFolder folder,
) async {
  final cache = await getTemporaryDirectory();
  final archive = await createRecordingArchive(folder.path, cache.path);
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(archive.path, mimeType: 'application/zip')],
      subject: 'OpenWearables Recording',
    ),
  );
}

Future<void> localRecorderOpenRecordingFile(
  LocalRecorderRecordingFile file,
) async {
  final result = await OpenFile.open(
    file.path,
    type: file.mimeType,
  );

  if (result.type != ResultType.done) {
    throw StateError(result.message);
  }
}
