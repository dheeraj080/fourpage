import 'dart:io';

import 'package:aread/src/presentation/platform/incoming_files_bridge.dart';
import 'package:aread/src/presentation/state/library_controller.dart';
import 'package:aread/src/presentation/utils/book_import_actions.dart';
import 'package:aread/src/presentation/utils/sample_epub_builder.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('IncomingFilesBridge', () {
    // flutter_test reports Android by default; restore that for other tests.
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);

    tearDown(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      IncomingFilesBridge.clearHandler();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('fourpages/incoming'), null);
    });

    test('does nothing off Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(IncomingFilesBridge.isSupported, isFalse);
      expect(await IncomingFilesBridge.take(), isEmpty);
    });

    test('parses copied files and skips malformed entries', () async {
      const channel = MethodChannel('fourpages/incoming');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          expect(call.method, 'takeIncomingFiles');
          return <Map<Object?, Object?>>[
            {'path': '/cache/a.epub', 'name': 'a.epub'},
            {'path': '/cache/b.pdf', 'name': 'b.pdf'},
            {'path': 7, 'name': 'broken.epub'},
          ];
        },
      );

      final files = await IncomingFilesBridge.take();
      expect(files.map((f) => f.name), ['a.epub', 'b.pdf']);
      expect(files.every((f) => f.path.startsWith('/cache/')), isTrue);
    });

    test('runs the handler when the native side pings', () async {
      var pings = 0;
      IncomingFilesBridge.setHandler(() async => pings++);

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        'fourpages/incoming',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('incomingFiles')),
        (_) {},
      );
      expect(pings, 1);
    });
  });

  group('Importing shared copies', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('fourpages_incoming_test_');
    });

    tearDown(() async {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('adds the book and deletes the cached copy', () async {
      final bytes = SampleEpubBuilder.buildEpubZip(
        title: 'Shared Book',
        author: 'Shared Author',
        chapterTexts: ['A chapter from another app'],
      );
      final file = File('${dir.path}/shared.epub');
      await file.writeAsBytes(bytes);

      final outcome = await BookImportActions.importIncomingFiles(null, [
        IncomingFile(path: file.path, name: 'shared.epub'),
      ]);

      expect(outcome.imported, 1);
      expect(outcome.failed, 0);
      expect(await file.exists(), isFalse);

      final book = LibraryController.instance.books.firstWhere(
        (b) => b.publication.metadata.title == 'Shared Book',
      );
      expect(book.publication.metadata.authors, contains('Shared Author'));
    });

    test('cleans up a copy of a book that is already in the library', () async {
      final bytes = SampleEpubBuilder.buildEpubZip(
        title: 'Duplicate Share',
        author: 'Author',
        chapterTexts: ['Only chapter'],
      );
      final first = File('${dir.path}/one.epub');
      await first.writeAsBytes(bytes);
      await BookImportActions.importIncomingFiles(null, [IncomingFile(path: first.path, name: 'one.epub')]);

      final second = File('${dir.path}/two.epub');
      await second.writeAsBytes(bytes);
      final outcome = await BookImportActions.importIncomingFiles(null, [
        IncomingFile(path: second.path, name: 'two.epub'),
      ]);

      expect(outcome.imported, 0);
      expect(await second.exists(), isFalse, reason: 'copies are cleaned up even when skipped');
    });
  });
}
