import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:aread/src/data/backup/fourpage_backup.dart';
import 'package:aread/src/data/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Uint8List _zip(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String pubId;

  setUp(() {
    pubId = 'backup-test-${DateTime.now().microsecondsSinceEpoch}';
  });

  Future<void> cleanUp() async {
    final db = await AppDatabase.instance.database;
    for (final table in const ['annotations', 'bookmarks', 'reader_preferences']) {
      await db.delete(table, where: 'publication_id = ?', whereArgs: [pubId]);
    }
    await db.delete('reading_progress', where: 'publication_id = ?', whereArgs: [pubId]);
  }

  tearDown(cleanUp);

  Future<Map<String, Object?>> insertAnnotation(String id, {String? note}) async {
    final db = await AppDatabase.instance.database;
    final row = <String, Object?>{
      'id': id,
      'publication_id': pubId,
      'locator_json': '{"href":"chapter1.xhtml"}',
      'text_quote': 'A quote',
      'text_prefix': '',
      'text_suffix': '',
      'note': note,
      'color_hex': '#FFD54F',
      'type': 'highlight',
      'created_at': '2026-01-02T03:04:05.000Z',
      'updated_at': '2026-01-02T03:04:05.000Z',
      'sync_status': 'synced',
    };
    await db.insert('annotations', row, conflictAlgorithm: ConflictAlgorithm.replace);
    return row;
  }

  group('FourpageBackup.parse', () {
    test('rejects a zip that is not a Fourpage backup', () {
      expect(
        () => FourpageBackup.parse(_zip({'hello.txt': 'hi'})),
        throwsA(isA<BackupFormatException>().having((e) => e.problem, 'problem', BackupProblem.notBackup)),
      );
    });

    test('rejects a backup made by a newer version', () {
      final bytes = _zip({
        'manifest.json': jsonEncode({'format': FourpageBackup.format, 'version': FourpageBackup.version + 1}),
        'data.json': '{}',
      });
      expect(
        () => FourpageBackup.parse(bytes),
        throwsA(isA<BackupFormatException>().having((e) => e.problem, 'problem', BackupProblem.newerVersion)),
      );
    });

    test('rejects damaged data', () {
      final bytes = _zip({
        'manifest.json': jsonEncode({'format': FourpageBackup.format, 'version': 1}),
        'data.json': 'not json',
      });
      expect(
        () => FourpageBackup.parse(bytes),
        throwsA(isA<BackupFormatException>().having((e) => e.problem, 'problem', BackupProblem.damaged)),
      );
    });

    test('ignores unknown columns and settings keys', () {
      final bytes = _zip({
        'manifest.json': jsonEncode({'format': FourpageBackup.format, 'version': 1}),
        'data.json': jsonEncode({
          'annotations': [
            {'id': 'a1', 'publication_id': 'p1', 'made_up': 'ignored'},
          ],
          'settings': {'language': 'fr', 'device_cache': 'ignored'},
        }),
      });

      final data = FourpageBackup.parse(bytes);
      expect(data.annotations.single.keys, isNot(contains('made_up')));
      expect(data.settings, {'language': 'fr'});
    });
  });

  group('FourpageBackup create and restore', () {
    test('round-trips saved items and backed-up settings', () async {
      final db = await AppDatabase.instance.database;
      await insertAnnotation('$pubId-a1', note: 'My note');
      await db.insert(
        'app_settings',
        {'key': 'language', 'value': 'fr'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      final data = FourpageBackup.parse(await FourpageBackup.create());
      final annotation = data.annotations.firstWhere((row) => row['id'] == '$pubId-a1');
      expect(annotation['note'], 'My note');
      expect(data.settings['language'], 'fr');
      expect(data.createdAt, isNotNull);
    });

    test('merge adds missing rows and keeps local settings', () async {
      final db = await AppDatabase.instance.database;
      await insertAnnotation('$pubId-a1', note: 'From backup');
      final backup = FourpageBackup.parse(await FourpageBackup.create());

      await db.delete('annotations', where: 'id = ?', whereArgs: ['$pubId-a1']);
      await db.insert(
        'app_settings',
        {'key': 'language', 'value': 'en'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      // The backup carries whatever language was set before this test line.
      backup.settings['language'] = 'fr';

      final summary = await FourpageBackup.restore(backup, replace: false);

      expect(summary.annotations, 1);
      final rows = await db.query('annotations', where: 'id = ?', whereArgs: ['$pubId-a1']);
      expect(rows.single['note'], 'From backup');
      final setting = await db.query('app_settings', where: 'key = ?', whereArgs: ['language']);
      expect(setting.single['value'], 'en', reason: 'merge never overwrites a local setting');
    });

    test('replace removes local notes and uses the backup settings', () async {
      final db = await AppDatabase.instance.database;
      await insertAnnotation('$pubId-a1', note: 'From backup');
      final backup = FourpageBackup.parse(await FourpageBackup.create());

      await insertAnnotation('$pubId-local', note: 'Only here');
      await db.insert(
        'app_settings',
        {'key': 'language', 'value': 'en'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      backup.settings['language'] = 'fr';

      await FourpageBackup.restore(backup, replace: true);

      final local = await db.query('annotations', where: 'id = ?', whereArgs: ['$pubId-local']);
      expect(local, isEmpty, reason: 'replace clears what was on this device');
      final backedUp = await db.query('annotations', where: 'id = ?', whereArgs: ['$pubId-a1']);
      expect(backedUp.single['note'], 'From backup');
      final setting = await db.query('app_settings', where: 'key = ?', whereArgs: ['language']);
      expect(setting.single['value'], 'fr');
    });

    test('merge keeps reading progress that was read more recently', () async {
      final db = await AppDatabase.instance.database;
      await db.insert(
        'reading_progress',
        {
          'publication_id': pubId,
          'locator_json': '{"href":"newer.xhtml"}',
          'percentage': 80.0,
          'last_read_at': '2030-01-01T00:00:00.000Z',
          'sync_status': 'synced',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      final backup = FourpageBackup.parse(await FourpageBackup.create());
      final backupProgress = backup.progress.firstWhere((row) => row['publication_id'] == pubId);
      backupProgress['locator_json'] = '{"href":"older.xhtml"}';
      backupProgress['percentage'] = 10.0;
      backupProgress['last_read_at'] = '2020-01-01T00:00:00.000Z';

      final summary = await FourpageBackup.restore(backup, replace: false);

      expect(summary.progress, 0);
      final rows = await db.query('reading_progress', where: 'publication_id = ?', whereArgs: [pubId]);
      expect(rows.single['percentage'], 80.0);
    });
  });
}
