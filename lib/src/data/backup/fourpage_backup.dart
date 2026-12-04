/// `.fourpage` backups: notes, progress and settings - not book files.
///
/// The zip holds `manifest.json` (what this is, which version wrote it) and
/// `data.json` (the rows). Publication IDs are content hashes, so restoring on
/// a device where the books are re-imported later reattaches everything.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:sqflite/sqflite.dart' as sqflite;

import '../database/app_database.dart';

/// Why a backup can't be read.
enum BackupProblem { notBackup, newerVersion, damaged }

class BackupFormatException implements Exception {
  final BackupProblem problem;
  const BackupFormatException(this.problem);

  @override
  String toString() => 'BackupFormatException(${problem.name})';
}

/// One parsed `.fourpage` file.
class FourpageBackupData {
  final DateTime? createdAt;
  final List<Map<String, Object?>> annotations;
  final List<Map<String, Object?>> bookmarks;
  final List<Map<String, Object?>> progress;
  final List<Map<String, Object?>> readerPreferences;
  final Map<String, String> settings;

  const FourpageBackupData({
    required this.createdAt,
    required this.annotations,
    required this.bookmarks,
    required this.progress,
    required this.readerPreferences,
    required this.settings,
  });

  /// Highlights, notes and bookmarks - the things the user can see.
  int get savedItemCount => annotations.length + bookmarks.length;

  int get totalCount => savedItemCount + progress.length + readerPreferences.length + settings.length;
}

/// How many backup rows were written by [FourpageBackup.restore].
class RestoreSummary {
  final int annotations;
  final int bookmarks;
  final int progress;
  final int readerPreferences;
  final int settings;

  const RestoreSummary({
    this.annotations = 0,
    this.bookmarks = 0,
    this.progress = 0,
    this.readerPreferences = 0,
    this.settings = 0,
  });

  int get total => annotations + bookmarks + progress + readerPreferences + settings;
}

class FourpageBackup {
  FourpageBackup._();

  static const format = 'fourpage-backup';
  static const version = 1;
  static const fileExtension = 'fourpage';

  /// App-wide settings that are user choices rather than device caches.
  /// Mirrors the keys in AppPreferences / AppThemeController / LibraryController.
  static const settingsKeys = <String>[
    'app_theme',
    'library_sort',
    'chapter_swipe_haptics',
    'reader_defaults',
    'haptics_enabled',
    'haptic_strength',
    'break_reminder_minutes',
    'daily_reminder_minutes',
    'notification_sound',
    'notification_sound_name',
    'language',
    'reader_padding',
    'reader_theme_chosen',
    'dynamic_book_background',
    'reader_contents_pane',
    'reader_settings_pane',
    'last_opened',
    'shelves',
    'book_title_overrides',
  ];

  static const _annotationColumns = {
    'id', 'publication_id', 'locator_json', 'text_quote', 'text_prefix', 'text_suffix',
    'note', 'color_hex', 'type', 'created_at', 'updated_at', 'sync_status',
  };
  static const _bookmarkColumns = {
    'id', 'publication_id', 'locator_json', 'title', 'created_at', 'sync_status',
  };
  static const _progressColumns = {
    'publication_id', 'locator_json', 'percentage', 'last_read_at', 'sync_status',
  };
  static const _preferencesColumns = {
    'publication_id', 'preferences_json', 'updated_at', 'sync_status',
  };

  /// Reads the current library data and packs it into `.fourpage` bytes.
  static Future<Uint8List> create({DateTime? now}) async {
    final db = await AppDatabase.instance.database;
    final settings = <String, String>{};
    final placeholders = List.filled(settingsKeys.length, '?').join(', ');
    for (final row in await db.query('app_settings', where: 'key IN ($placeholders)', whereArgs: settingsKeys)) {
      final key = row['key'];
      final value = row['value'];
      if (key is String && value is String) settings[key] = value;
    }

    final data = <String, Object?>{
      'annotations': await db.query('annotations'),
      'bookmarks': await db.query('bookmarks'),
      'progress': await db.query('reading_progress'),
      'readerPreferences': await db.query('reader_preferences'),
      'settings': settings,
    };
    final manifest = <String, Object?>{
      'format': format,
      'version': version,
      'createdAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'counts': {
        'annotations': (data['annotations'] as List).length,
        'bookmarks': (data['bookmarks'] as List).length,
        'progress': (data['progress'] as List).length,
        'readerPreferences': (data['readerPreferences'] as List).length,
        'settings': settings.length,
      },
    };

    final archive = Archive();
    archive.addFile(ArchiveFile.string('manifest.json', jsonEncode(manifest)));
    archive.addFile(ArchiveFile.string('data.json', jsonEncode(data)));
    final bytes = ZipEncoder().encode(archive);
    if (bytes == null) throw const BackupFormatException(BackupProblem.damaged);
    return Uint8List.fromList(bytes);
  }

  /// Reads a `.fourpage` file. Throws [BackupFormatException] when it isn't
  /// one of ours, was written by a newer version, or is damaged.
  static FourpageBackupData parse(List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
    } catch (_) {
      throw const BackupFormatException(BackupProblem.notBackup);
    }

    final manifest = _readJson(archive, 'manifest.json');
    if (manifest == null || manifest['format'] != format) {
      throw const BackupFormatException(BackupProblem.notBackup);
    }
    final fileVersion = manifest['version'];
    if (fileVersion is! int || fileVersion < 1) {
      throw const BackupFormatException(BackupProblem.damaged);
    }
    if (fileVersion > version) {
      throw const BackupFormatException(BackupProblem.newerVersion);
    }

    final data = _readJson(archive, 'data.json');
    if (data == null) throw const BackupFormatException(BackupProblem.damaged);

    final rawSettings = data['settings'];
    final settings = <String, String>{};
    if (rawSettings is Map) {
      for (final entry in rawSettings.entries) {
        if (entry.key is String && entry.value is String && settingsKeys.contains(entry.key)) {
          settings[entry.key as String] = entry.value as String;
        }
      }
    }

    final createdAt = DateTime.tryParse('${manifest['createdAt'] ?? ''}');
    return FourpageBackupData(
      createdAt: createdAt,
      annotations: _rows(data['annotations'], _annotationColumns),
      bookmarks: _rows(data['bookmarks'], _bookmarkColumns),
      progress: _rows(data['progress'], _progressColumns),
      readerPreferences: _rows(data['readerPreferences'], _preferencesColumns),
      settings: settings,
    );
  }

  /// Writes [data] into the database. Merge keeps local values and only adds
  /// what is missing (newer reading progress wins); replace clears notes,
  /// bookmarks, progress, per-book settings and the backed-up app settings
  /// first. Book files and the library catalog are never touched.
  static Future<RestoreSummary> restore(FourpageBackupData data, {required bool replace}) async {
    final db = await AppDatabase.instance.database;
    var summary = const RestoreSummary();
    await db.transaction((txn) async {
      if (replace) {
        for (final table in const ['annotations', 'bookmarks', 'reading_progress', 'reader_preferences']) {
          await txn.delete(table);
        }
        final placeholders = List.filled(settingsKeys.length, '?').join(', ');
        await txn.delete('app_settings', where: 'key IN ($placeholders)', whereArgs: settingsKeys);
      }

      var annotations = 0;
      for (final row in data.annotations) {
        annotations += await _insert(txn, 'annotations', row, replace: replace);
      }
      var bookmarks = 0;
      for (final row in data.bookmarks) {
        bookmarks += await _insert(txn, 'bookmarks', row, replace: replace);
      }
      final progress = await _restoreProgress(txn, data.progress, replace: replace);
      var preferences = 0;
      for (final row in data.readerPreferences) {
        preferences += await _insert(txn, 'reader_preferences', row, replace: replace);
      }
      var settings = 0;
      for (final entry in data.settings.entries) {
        settings += await _insert(
          txn,
          'app_settings',
          {'key': entry.key, 'value': entry.value},
          replace: replace,
        );
      }

      summary = RestoreSummary(
        annotations: annotations,
        bookmarks: bookmarks,
        progress: progress,
        readerPreferences: preferences,
        settings: settings,
      );
    });
    return summary;
  }

  static Future<int> _insert(
    sqflite.DatabaseExecutor txn,
    String table,
    Map<String, Object?> row, {
    required bool replace,
  }) async {
    final id = await txn.insert(
      table,
      row,
      conflictAlgorithm: replace ? sqflite.ConflictAlgorithm.replace : sqflite.ConflictAlgorithm.ignore,
    );
    return id > 0 ? 1 : 0;
  }

  /// Merge reads the progress from the side that read most recently.
  static Future<int> _restoreProgress(
    sqflite.DatabaseExecutor txn,
    List<Map<String, Object?>> rows, {
    required bool replace,
  }) async {
    var written = 0;
    for (final row in rows) {
      final publicationId = row['publication_id'];
      if (replace || publicationId == null) {
        await txn.insert('reading_progress', row, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
        written++;
        continue;
      }
      final local = await txn.query(
        'reading_progress',
        where: 'publication_id = ?',
        whereArgs: [publicationId],
        limit: 1,
      );
      if (local.isEmpty) {
        await txn.insert('reading_progress', row);
        written++;
        continue;
      }
      final backupDate = DateTime.tryParse('${row['last_read_at'] ?? ''}');
      final localDate = DateTime.tryParse('${local.first['last_read_at'] ?? ''}');
      if (backupDate != null && (localDate == null || backupDate.isAfter(localDate))) {
        await txn.update(
          'reading_progress',
          row,
          where: 'publication_id = ?',
          whereArgs: [publicationId],
        );
        written++;
      }
    }
    return written;
  }

  static Map<String, Object?>? _readJson(Archive archive, String name) {
    ArchiveFile? file;
    for (final entry in archive.files) {
      if (entry.name == name) {
        file = entry;
        break;
      }
    }
    if (file == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(file.content as List<int>));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      throw const BackupFormatException(BackupProblem.damaged);
    }
  }

  /// Keeps the known columns only, so a hand-edited or newer backup can't
  /// break the insert with unknown fields.
  static List<Map<String, Object?>> _rows(Object? value, Set<String> columns) {
    if (value is! List) return const [];
    final rows = <Map<String, Object?>>[];
    for (final item in value) {
      if (item is! Map) continue;
      rows.add({
        for (final entry in item.entries)
          if (entry.key is String && columns.contains(entry.key)) entry.key as String: entry.value,
      });
    }
    return rows;
  }
}
