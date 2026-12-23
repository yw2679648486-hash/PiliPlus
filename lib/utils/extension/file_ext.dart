import 'dart:io' show FileSystemEntity, Directory, File;

extension FileSystemEntityExt on FileSystemEntity {
  Future<void> tryDel({bool recursive = false}) =>
      delete(recursive: recursive).catchError((_) => this);
}

extension DirectoryExt on Directory {
  Future<bool> lengthGte(int length) async {
    int count = 0;
    await for (final _ in list()) {
      if (++count == length) return true;
    }
    return false;
  }
}

extension FileExt on File {
  /// Replaces the content in one step, so that an interruption leaves either
  /// the old or the new content. Don't run two of these on the same file.
  Future<void> writeAtomically(List<int> bytes) async {
    final tmp = File('$path.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(path);
  }

  Future<void> moveOrCopy(String newPath) async {
    try {
      await rename(newPath);
    } catch (_) {
      await copy(newPath);
      await tryDel();
    }
  }
}
