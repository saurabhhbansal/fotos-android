import 'dart:io';

/// The pictures for the large view of photos that are only in Drime. Each is made from the original the first time a
/// photo is opened and kept in its own folder, so that it is there without a connection and large pictures don't push
/// the small ones out of the app's cache. Beyond [limit], the longest unseen go first, as `PreviewPolicy` of the iPhone
/// app has it.
class PreviewCache {
  final Directory directory;
  final int limit;

  /// What is stored, once it was counted
  int? _bytes;

  PreviewCache(this.directory, {this.limit = 2 << 30});

  File _file(String name) => File('${directory.path}/$name.jpg');

  /// The one kept as [name], which counts as seen now.
  Future<File?> get(String name) async {
    final file = _file(name);
    if (!file.existsSync()) {
      return null;
    }
    await file.setLastModified(DateTime.now());
    return file;
  }

  /// Keeps what [make] writes to the path it is given as [name]. null: nothing came of it.
  Future<File?> put(String name, Future<bool> Function(String path) make) async {
    await directory.create(recursive: true);
    final made = File('${_file(name).path}.new');
    if (!await make(made.path) || !made.existsSync()) {
      if (made.existsSync()) {
        await made.delete();
      }
      return null;
    }
    final file = await made.rename(_file(name).path);
    await _trim(await file.length());
    return file;
  }

  /// Removes those whose name [isGone].
  Future<void> removeWhere(bool Function(String name) isGone) async {
    for (final file in _files()) {
      if (isGone(file.uri.pathSegments.last.split('.').first)) {
        await file.delete();
        _bytes = null;
      }
    }
  }

  Future<void> clear() async {
    _bytes = null;
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  }

  List<File> _files() => directory.existsSync()
      ? directory.listSync().whereType<File>().where((file) => file.path.endsWith('.jpg')).toList()
      : const [];

  /// Makes room once [added] bytes took it over the limit, down to nine tenths of it, so that not every new picture
  /// starts this.
  Future<void> _trim(int added) async {
    final known = _bytes;
    if (known != null && known + added <= limit) {
      _bytes = known + added;
      return;
    }
    final files = [for (final file in _files()) (file: file, stat: file.statSync())]
      ..sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
    var bytes = files.fold(0, (sum, file) => sum + file.stat.size);
    if (bytes > limit) {
      for (final (:file, :stat) in files) {
        if (bytes <= limit * 9 ~/ 10) {
          break;
        }
        await file.delete();
        bytes -= stat.size;
      }
    }
    _bytes = bytes;
  }
}
