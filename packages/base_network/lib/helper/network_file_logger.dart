import 'dart:async';
import 'dart:io';

import 'package:base_network/helper/network_logging.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

/// Appends network log lines to `network_logs/network_logNNN.txt` in the app's
/// documents folder.
///
/// Debug builds only ([NetworkLogging.enabled]). That folder is visible in the
/// iOS Files app. Anywhere else this class writes and reads nothing and creates
/// no folder; [initialize] instead deletes the folder an older build left, so
/// the lines it holds do not stay on the device.
class FileLogger {
  static final FileLogger _instance = FileLogger._internal();

  factory FileLogger() => _instance;

  FileLogger._internal() : _documentsDirectory = getApplicationDocumentsDirectory;

  /// Test-only: a logger of its own that looks for the folder under
  /// [documentsDirectory] instead of the app's documents folder.
  @visibleForTesting
  FileLogger.forTesting({required final Future<Directory> Function() documentsDirectory})
      : _documentsDirectory = documentsDirectory;

  final Future<Directory> Function() _documentsDirectory;

  static const String _logFolder = 'network_logs';
  static const int _maxFileSize = 2 * 1024 * 1024; // 2MB
  static const int _maxFiles = 5; // Keep last 5 log files
  static const String _logPrefix = 'network_log';
  static const String _logExtension = '.txt';

  final Lock _lock = Lock();
  Directory? _logDirectory;
  RandomAccessFile? _currentFile;
  int _currentFileIndex = 0;
  bool _leftoversDeleted = false;

  /// Opens today's log file (debug builds). Anywhere else it opens nothing and
  /// deletes the `network_logs` folder an older build wrote, once per run.
  Future<void> initialize() async {
    try {
      await _lock.synchronized(() async {
        if (!NetworkLogging.enabled) {
          await _deleteLeftovers();
          return;
        }
        if (_logDirectory != null) return;

        final Directory appDocDir = await _documentsDirectory();
        _logDirectory = Directory(path.join(appDocDir.path, _logFolder));

        if (!_logDirectory!.existsSync()) {
          await _logDirectory!.create(recursive: true);
        }

        await _rotateLogsIfNeeded();
        await _openNextFile();
      });
    } on Exception catch (exception) {
      debugPrint("VVK : No such file or directory $exception");
    }
  }

  /// Deletes the log folder, files and all.
  ///
  /// File by file, so one that cannot be deleted (locked, read-only) does not keep
  /// the others on the device, and then the folder itself. It counts as done only
  /// once the folder is gone; otherwise the next call, or the next launch, tries
  /// again for what is left.
  Future<void> _deleteLeftovers() async {
    if (_leftoversDeleted) return;
    await _currentFile?.close();
    _currentFile = null;
    _logDirectory = null;
    final Directory appDocDir = await _documentsDirectory();
    final Directory folder = Directory(path.join(appDocDir.path, _logFolder));
    if (!folder.existsSync()) {
      _leftoversDeleted = true;
      return;
    }

    int notDeleted = 0;
    List<FileSystemEntity> entries = <FileSystemEntity>[];
    try {
      entries = await folder.list(recursive: true, followLinks: false).toList();
    } on FileSystemException catch (exception) {
      debugPrint('network_logs: cannot list the old log folder: $exception');
    }
    for (final File file in entries.whereType<File>()) {
      try {
        await file.delete();
      } on FileSystemException {
        notDeleted++;
      }
    }
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // What is still in it is the files counted above, or a folder that could not
      // be listed; the check below decides whether this is done.
    }

    _leftoversDeleted = !folder.existsSync();
    if (!_leftoversDeleted) {
      debugPrint('network_logs: $notDeleted old log files could not be deleted, will retry');
    }
  }

  /// Test-only: forgets that the old folder was already deleted, so the next
  /// [initialize] looks for it again (this logger is one object for the whole run).
  @visibleForTesting
  void resetLeftoverCleanupForTesting() => _leftoversDeleted = false;

  Future<void> _rotateLogsIfNeeded() async {
    final List<File> files = await _logDirectory!
        .list()
        .where((final FileSystemEntity entity) => entity is File)
        .map((final FileSystemEntity entity) => entity as File)
        .toList();

    // Sort files by modified time
    files.sort((final File a, final File b) => b.statSync().modified.compareTo(a.statSync().modified));

    // Delete oldest files if over limit
    while (files.length >= _maxFiles) {
      await files.removeLast().delete();
    }
  }

  Future<void> _openNextFile() async {
    _currentFileIndex = await _getNextFileIndex();
    final String fileName = '$_logPrefix${_currentFileIndex.toString().padLeft(3, '0')}$_logExtension';
    final File file = File(path.join(_logDirectory!.path, fileName));

    _currentFile = await file.open(mode: FileMode.writeOnlyAppend);
  }

  Future<int> _getNextFileIndex() async {
    final List<FileSystemEntity> files = await _logDirectory!.list().toList();
    if (files.isEmpty) return 0;

    final File? lastFile = files
        .whereType<File>()
        .where((final File f) => f.path.endsWith(_logExtension))
        .fold<File?>(
            null,
            (final File? prev, final File element) =>
                prev == null || element.path.compareTo(prev.path) > 0 ? element : prev);

    return lastFile != null ? _extractFileNumber(lastFile.path) + 1 : 0;
  }

  int _extractFileNumber(final String? filePath) {
    if (filePath == null) return -1;
    final String fileName = path.basename(filePath);
    final RegExp regex = RegExp(r'(\d{3})' + _logExtension + r'$');
    final RegExpMatch? match = regex.firstMatch(fileName);
    return match != null ? int.parse(match.group(1)!) : -1;
  }

  Future<void> writeLog(final String message, {final String level = 'INFO'}) async {
    if (!NetworkLogging.enabled) return;
    await initialize();
    await _lock.synchronized(() async {
      final String timestamp = DateTime.now().toIso8601String();
      final String logEntry = '[$timestamp][$level] $message\n';

      // Check current file size
      final int position = await _currentFile!.position();
      if (position + logEntry.length > _maxFileSize) {
        await _currentFile!.close();
        await _openNextFile();
        await _rotateLogsIfNeeded();
      }

      await _currentFile!.writeString(logEntry);
    });
  }

  Future<List<String>> readLogs({final int maxLines = 100}) async {
    if (!NetworkLogging.enabled) return const <String>[];
    await initialize();
    return await _lock.synchronized(() async {
      final List<File> files = await _logDirectory!
          .list()
          .where((final FileSystemEntity entity) => entity is File)
          .map((final FileSystemEntity entity) => entity as File)
          .toList();

      files.sort((final File a, final File b) => b.path.compareTo(a.path));

      final List<String> lines = <String>[];
      for (final File file in files) {
        final List<String> content = await file.readAsLines();
        lines.addAll(content.reversed);
        if (lines.length >= maxLines) break;
      }

      return lines.take(maxLines).toList().reversed.toList();
    });
  }

  Future<void> clearLogs() async {
    await initialize();
    if (!NetworkLogging.enabled) return;
    await _lock.synchronized(() async {
      if (_logDirectory!.existsSync()) {
        await _logDirectory!.delete(recursive: true);
        await _logDirectory!.create();
        await _openNextFile();
      }
    });
  }

  Future<String> get currentLogPath async {
    if (!NetworkLogging.enabled) return '';
    await initialize();
    return path.join(_logDirectory!.path,
        '$_logPrefix${_currentFileIndex.toString().padLeft(3, '0')}$_logExtension');
  }
}
