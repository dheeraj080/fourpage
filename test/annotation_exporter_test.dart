import 'package:aread/src/data/export/annotation_exporter.dart';
import 'package:aread/src/domain/entities/annotation.dart';
import 'package:aread/src/domain/entities/bookmark.dart';
import 'package:aread/src/domain/entities/locator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ExportEntry', () {
    test('maps an annotation to its saved kind and keeps the location', () {
      final annotation = Annotation(
        id: 'a1',
        publicationId: 'p1',
        locator: const Locator(href: 'chapter1.xhtml#aread:12'),
        textQuote: 'A line worth keeping',
        note: 'Why it matters',
        colorHex: '#AABBCC',
        type: AnnotationType.note,
        createdAt: DateTime(2026, 1, 2),
        updatedAt: DateTime(2026, 1, 3),
      );

      final entry = ExportEntry.fromAnnotation(bookTitle: 'Book', author: 'Writer', annotation: annotation);

      expect(entry.type, ExportType.note);
      expect(entry.bookTitle, 'Book');
      expect(entry.author, 'Writer');
      expect(entry.text, 'A line worth keeping');
      expect(entry.note, 'Why it matters');
      expect(entry.location, 'chapter1.xhtml#aread:12');
      expect(entry.colorHex, '#AABBCC');
      expect(entry.createdAt, DateTime(2026, 1, 2));
    });

    test('uses the bookmark title as text', () {
      final bookmark = Bookmark(
        id: 'b1',
        publicationId: 'p1',
        locator: const Locator(href: 'chapter2.xhtml'),
        title: 'The storm',
        createdAt: DateTime(2026, 2, 3),
      );

      final entry = ExportEntry.fromBookmark(bookTitle: 'Book', author: '', bookmark: bookmark);

      expect(entry.type, ExportType.bookmark);
      expect(entry.text, 'The storm');
      expect(entry.location, 'chapter2.xhtml');
    });
  });

  group('AnnotationExporter.toMarkdown', () {
    test('writes one section per book with highlights, notes and bookmarks', () {
      final markdown = AnnotationExporter.toMarkdown(
        [
          ExportEntry(
            bookTitle: 'Dune',
            author: 'Frank Herbert',
            type: ExportType.highlight,
            text: 'Fear is the mind-killer.\nSecond line',
            note: 'Key line',
            location: 'ch1.xhtml#aread:0',
            createdAt: DateTime(2026, 1, 2),
          ),
          ExportEntry(
            bookTitle: 'Dune',
            author: 'Frank Herbert',
            type: ExportType.note,
            text: 'The spice must flow',
            note: 'My thought',
            location: 'ch2.xhtml',
            createdAt: DateTime(2026, 1, 3),
          ),
          ExportEntry(
            bookTitle: 'Dune',
            author: 'Frank Herbert',
            type: ExportType.bookmark,
            text: 'Chapter 1',
            location: 'ch1.xhtml',
            createdAt: DateTime(2026, 1, 4),
          ),
          ExportEntry(
            bookTitle: 'Emma',
            author: 'Jane Austen',
            type: ExportType.highlight,
            text: 'A quote',
            location: 'emma1.xhtml',
            createdAt: DateTime(2026, 2, 1),
          ),
        ],
        exportedAt: DateTime(2026, 12, 4),
      );

      expect(markdown, startsWith('_Exported from Fourpage on 2026-12-04._'));
      expect(markdown, contains('# Dune'));
      expect(markdown, contains('by Frank Herbert'));
      expect(markdown, contains('## Highlights'));
      expect(markdown, contains('> Fear is the mind-killer.'));
      expect(markdown, contains('> Second line'));
      expect(markdown, contains('Note: Key line'));
      expect(markdown, contains('`ch1.xhtml#aread:0` · 2026-01-02'));
      expect(markdown, contains('## Notes'));
      expect(markdown, contains('### My thought'));
      expect(markdown, contains('> The spice must flow'));
      expect(markdown, contains('## Bookmarks'));
      expect(markdown, contains('- Chapter 1 · `ch1.xhtml` · 2026-01-04'));
      expect(markdown, contains('# Emma'));
      // Books are separated with a horizontal rule.
      expect(markdown, contains('---'));
      expect(markdown.indexOf('# Dune'), lessThan(markdown.indexOf('# Emma')));
    });

    test('leaves out headings for empty kinds and marks missing quotes', () {
      final markdown = AnnotationExporter.toMarkdown([
        ExportEntry(
          bookTitle: 'Untitled',
          type: ExportType.highlight,
          location: '',
          createdAt: DateTime(2026, 5, 6),
        ),
      ]);

      expect(markdown, isNot(contains('## Notes')));
      expect(markdown, isNot(contains('## Bookmarks')));
      expect(markdown, contains('> (no text)'));
      expect(markdown, contains('`—`'));
      expect(markdown, isNot(contains('by ')));
    });
  });

  group('AnnotationExporter.toCsv', () {
    test('quotes and escapes every field, including newlines and quotes', () {
      final csv = AnnotationExporter.toCsv([
        ExportEntry(
          bookTitle: 'A, B',
          author: 'X "Y"',
          type: ExportType.highlight,
          text: 'line1\nline2',
          location: 'c.xhtml',
          colorHex: '#FFD54F',
          createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
        ),
      ]);

      final lines = csv.split('\n');
      expect(lines.first, 'Book,Author,Type,Text,Note,Location,Colour,Created');
      expect(
        csv,
        contains(
          '"A, B","X ""Y""","highlight","line1\nline2","","c.xhtml","#FFD54F","2026-01-02T03:04:05.000Z"',
        ),
      );
    });

    test('writes only the header when there is nothing to export', () {
      final csv = AnnotationExporter.toCsv(const []);
      expect(csv.trim(), 'Book,Author,Type,Text,Note,Location,Colour,Created');
    });
  });
}
