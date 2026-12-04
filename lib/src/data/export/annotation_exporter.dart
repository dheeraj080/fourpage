/// Turns saved highlights, notes and bookmarks into Markdown or CSV.
///
/// Pure string building (no Flutter or file access) so the output is easy to
/// test; [AnnotationExportActions] handles the share sheet and file names.
library;

import '../../domain/entities/annotation.dart';
import '../../domain/entities/bookmark.dart';

enum ExportType { highlight, note, bookmark }

class ExportEntry {
  final String bookTitle;
  final String? author;
  final ExportType type;

  /// The highlighted/bookmarked text, or the note body for plain notes.
  final String? text;

  /// An extra note attached to a highlight.
  final String? note;
  final String location;
  final String colorHex;
  final DateTime createdAt;

  const ExportEntry({
    required this.bookTitle,
    this.author,
    required this.type,
    this.text,
    this.note,
    this.location = '',
    this.colorHex = '',
    required this.createdAt,
  });

  factory ExportEntry.fromAnnotation({
    required String bookTitle,
    String? author,
    required Annotation annotation,
  }) {
    final type = switch (annotation.type) {
      AnnotationType.bookmark => ExportType.bookmark,
      AnnotationType.note => ExportType.note,
      AnnotationType.highlight => ExportType.highlight,
    };
    return ExportEntry(
      bookTitle: bookTitle,
      author: author,
      type: type,
      text: annotation.textQuote,
      note: annotation.note,
      location: annotation.locator.href,
      colorHex: annotation.colorHex,
      createdAt: annotation.createdAt,
    );
  }

  factory ExportEntry.fromBookmark({
    required String bookTitle,
    String? author,
    required Bookmark bookmark,
  }) =>
      ExportEntry(
        bookTitle: bookTitle,
        author: author,
        type: ExportType.bookmark,
        text: bookmark.title,
        location: bookmark.locator.href,
        createdAt: bookmark.createdAt,
      );

  String get locationLabel {
    final href = location.trim();
    return href.isEmpty ? '—' : href;
  }
}

class AnnotationExporter {
  AnnotationExporter._();

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// A readable document, one section per book, with Highlights, Notes and
  /// Bookmarks under it. Entries keep the order they are given in.
  static String toMarkdown(
    List<ExportEntry> entries, {
    DateTime? exportedAt,
  }) {
    final buffer = StringBuffer();
    if (exportedAt != null) {
      buffer.writeln('_Exported from Fourpage on ${_date(exportedAt)}._');
      buffer.writeln();
    }

    // One section per book, in the order the books first appear.
    final groups = <String, List<ExportEntry>>{};
    for (final entry in entries) {
      final key = '${entry.bookTitle}\u0000${entry.author ?? ''}';
      groups.putIfAbsent(key, () => []).add(entry);
    }

    var first = true;
    for (final group in groups.values) {
      final head = group.first;
      if (!first) buffer.writeln('---');
      first = false;

      buffer.writeln('# ${head.bookTitle}');
      final author = head.author?.trim() ?? '';
      if (author.isNotEmpty) {
        buffer.writeln();
        buffer.writeln('by $author');
      }
      buffer.writeln();

      final highlights = group.where((e) => e.type == ExportType.highlight).toList();
      final notes = group.where((e) => e.type == ExportType.note).toList();
      final bookmarks = group.where((e) => e.type == ExportType.bookmark).toList();

      if (highlights.isNotEmpty) {
        buffer.writeln('## Highlights');
        buffer.writeln();
        for (final e in highlights) {
          _writeQuote(buffer, e.text);
          final note = e.note?.trim() ?? '';
          if (note.isNotEmpty) {
            buffer.writeln();
            buffer.writeln('Note: $note');
          }
          buffer.writeln();
          buffer.writeln('`${e.locationLabel}` · ${_date(e.createdAt)}');
          buffer.writeln();
        }
      }

      if (notes.isNotEmpty) {
        buffer.writeln('## Notes');
        buffer.writeln();
        for (final e in notes) {
          final body = (e.note?.trim().isNotEmpty ?? false) ? e.note!.trim() : (e.text?.trim() ?? '');
          buffer.writeln('### ${body.isEmpty ? 'Note' : body.replaceAll('\n', ' ')}');
          buffer.writeln();
          final quote = e.text?.trim() ?? '';
          if (quote.isNotEmpty) {
            _writeQuote(buffer, quote);
            buffer.writeln();
          }
          buffer.writeln('`${e.locationLabel}` · ${_date(e.createdAt)}');
          buffer.writeln();
        }
      }

      if (bookmarks.isNotEmpty) {
        buffer.writeln('## Bookmarks');
        buffer.writeln();
        for (final e in bookmarks) {
          final title = e.text?.trim() ?? '';
          buffer.writeln('- ${title.isEmpty ? 'Bookmark' : title} · `${e.locationLabel}` · ${_date(e.createdAt)}');
        }
        buffer.writeln();
      }
    }

    return buffer.toString().trimRight() + '\n';
  }

  static void _writeQuote(StringBuffer buffer, String? text) {
    final value = text?.trim() ?? '';
    if (value.isEmpty) {
      buffer.writeln('> (no text)');
      return;
    }
    for (final line in value.split('\n')) {
      buffer.writeln(line.trim().isEmpty ? '>' : '> ${line.trimRight()}');
    }
  }

  /// One row per saved item. Fields are always quoted so commas, quotes and
  /// newlines inside a note survive.
  static String toCsv(List<ExportEntry> entries) {
    final buffer = StringBuffer();
    buffer.writeln('Book,Author,Type,Text,Note,Location,Colour,Created');
    for (final e in entries) {
      buffer.writeln([
        e.bookTitle,
        e.author ?? '',
        e.type.name,
        e.text ?? '',
        e.note ?? '',
        e.location,
        e.colorHex,
        e.createdAt.toIso8601String(),
      ].map(_csvField).join(','));
    }
    return buffer.toString();
  }

  static String _csvField(String value) => '"${value.replaceAll('"', '""')}"';
}
