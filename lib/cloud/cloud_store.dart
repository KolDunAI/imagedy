import 'dart:typed_data';

/// A project in the cloud is one file: the project folder in a ZIP.
const projectFileExtension = '.multiedy';

/// A project file in the cloud. [etag] changes together with the content.
class RemoteFile {
  const RemoteFile(
    this.name,
    this.etag,
    this.modified,
    this.size, {
    this.id = '',
  });
  final String name;
  final String etag;
  final DateTime modified;
  final int size;

  /// Google Drive id: names may repeat there.
  final String id;
}

/// A failure with a text for the user.
class CloudException implements Exception {
  const CloudException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The folder with projects in the cloud.
abstract class CloudStore {
  /// Finds the folder or creates it. true: there was none.
  Future<bool> ensureFolder();

  /// Project files in the folder.
  Future<List<RemoteFile>> list();

  Future<Uint8List> download(RemoteFile f);

  /// Uploads a new file or a new version of [replace]. Returns what is in the
  /// cloud now.
  Future<RemoteFile> upload(
    String name,
    List<int> bytes, {
    RemoteFile? replace,
  });

  Future<void> delete(RemoteFile f);

  void close();
}
