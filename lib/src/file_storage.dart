import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:universal_io/io.dart'
    show
        Directory,
        File,
        FileSystemEntity,
        FileSystemEntityType,
        FileSystemException,
        Link;

import 'async_lock.dart';
import 'storage.dart';

/// Persist [Cookies] in the host file storage.
class FileStorage implements Storage {
  FileStorage([this.dir]) : shouldCreateDirectory = true;

  @visibleForTesting
  FileStorage.test(this.dir, {this.shouldCreateDirectory = false});

  /// Where the cookie files should be saved.
  ///
  /// When using the [FileStorage] in Flutter apps, use `path_provider`
  /// to obtain available directories.
  final String? dir;

  /// A storage can be used across different jars, so this cannot be final.
  late String _currentDirectory;

  @visibleForTesting
  final bool shouldCreateDirectory;

  @visibleForTesting
  String get currentDirectory => _currentDirectory;

  String? Function(Uint8List list)? readPreHandler;
  List<int> Function(String value)? writePreHandler;

  final AsyncLock _lock = AsyncLock();
  final Random _random = Random();
  int _tempWriteSeq = 0;

  Future<T> _withLock<T>(FutureOr<T> Function() action) {
    if (identical(Zone.current[this], true)) {
      return Future<T>.sync(action);
    }
    return _lock.synchronized(
      () => runZoned(
        () => Future<T>.sync(action),
        zoneValues: <Object, Object?>{this: true},
      ),
    );
  }

  /// Runs [action] exclusively against the subdirectory for
  /// ([persistSession], [ignoreExpires]).
  @internal
  Future<T> runInScope<T>(
    bool persistSession,
    bool ignoreExpires,
    FutureOr<T> Function() action,
  ) {
    return _withLock(() async {
      _setDirectory(persistSession, ignoreExpires);
      await _makeCookieDir();
      return await action();
    });
  }

  void _setDirectory(bool persistSession, bool ignoreExpires) {
    if (dir != null && dir!.trim().isEmpty) {
      throw ArgumentError.value(dir, 'dir', 'Directory path cannot be empty');
    }
    // 4 indicates v4 starts to use a new path.
    String baseDir = dir?.replaceAll('\\', '/') ?? '.cookies/4/';
    if (!baseDir.endsWith('/')) {
      baseDir += '/';
    }
    final StringBuffer sb = StringBuffer(baseDir)
      ..write('ie${ignoreExpires ? 1 : 0}')
      ..write('_ps${persistSession ? 1 : 0}')
      ..write('/');
    _currentDirectory = sb.toString();
  }

  @override
  Future<void> init(bool persistSession, bool ignoreExpires) {
    return _withLock(() async {
      _setDirectory(persistSession, ignoreExpires);
      await _makeCookieDir();
    });
  }

  String _resolvePath(String key) {
    if (key.isEmpty || key == '.' || key == '..') {
      throw ArgumentError.value(key, 'key', 'Invalid storage key');
    }
    for (var i = 0; i < key.length; i++) {
      final code = key.codeUnitAt(i);
      if (code < 0x20 ||
          code == 0x7f ||
          code == 0x2f /* / */ ||
          code == 0x5c /* \ */ ||
          code == 0x3a /* : */) {
        throw ArgumentError.value(key, 'key', 'Invalid storage key');
      }
    }
    return '$_currentDirectory$key';
  }

  @override
  Future<void> delete(String key) {
    return _withLock(() async {
      final path = _resolvePath(key);
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return;
      }
      if (type == FileSystemEntityType.directory) {
        throw FileSystemException(
          'Refusing to delete directory via storage key',
          path,
        );
      }
      if (type == FileSystemEntityType.link) {
        await Link(path).delete();
      } else {
        await File(path).delete();
      }
    });
  }

  // TODO(EVERYONE): Remove keys since it's useless in the next major version.
  @override
  Future<void> deleteAll(List<String> keys) {
    return _withLock(() async {
      final directory = Directory(_currentDirectory);
      if (directory.existsSync()) {
        await directory.delete(recursive: true);
      }
    });
  }

  @override
  Future<String?> read(String key) {
    return _withLock(() async {
      final path = _resolvePath(key);
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return null;
      }
      if (type != FileSystemEntityType.file) {
        throw FileSystemException(
          'Refusing to read non-regular file via storage key',
          path,
        );
      }
      final file = File(path);
      if (readPreHandler != null) {
        return readPreHandler!(await file.readAsBytes());
      } else {
        return file.readAsString();
      }
    });
  }

  @override
  Future<void> write(String key, String value) {
    return _withLock(() async {
      await _makeCookieDir();
      final targetPath = _resolvePath(key);
      final existingType =
          FileSystemEntity.typeSync(targetPath, followLinks: false);
      if (existingType != FileSystemEntityType.notFound &&
          existingType != FileSystemEntityType.file) {
        throw FileSystemException(
          'Refusing to overwrite non-regular file via storage key',
          targetPath,
        );
      }
      final tempFile = File(
        '$_currentDirectory.tmp_${DateTime.now().microsecondsSinceEpoch}_${_tempWriteSeq++}_${_random.nextInt(0x7fffffff)}',
      );
      try {
        if (writePreHandler != null) {
          await tempFile.writeAsBytes(writePreHandler!(value), flush: true);
        } else {
          await tempFile.writeAsString(value, flush: true);
        }
        await tempFile.rename(targetPath);
      } catch (_) {
        if (tempFile.existsSync()) {
          try {
            await tempFile.delete();
          } catch (_) {
            // Best-effort temp file cleanup.
          }
        }
        rethrow;
      }
    });
  }

  Future<void> _makeCookieDir() async {
    if (!shouldCreateDirectory) {
      return;
    }
    final directory = Directory(_currentDirectory);
    if (!directory.existsSync()) {
      await directory.create(recursive: true);
    }
  }
}
