/// The system share sheet for exported highlights, notes and bookmarks.
///
/// The Markdown and CSV text comes from `AnnotationExporter`; this layer asks
/// for the format, writes a file and hands it to `share_plus`.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../l10n/l10n.dart';
import '../../data/export/annotation_exporter.dart';
import '../layout/adaptive_sheet.dart';
import '../theme/app_colors.dart';
import '../widgets/book_actions.dart' show safeFileName;

enum ExportFormat { markdown, csv }

/// Asks Markdown or CSV, then opens the share sheet. Does nothing (with a
/// hint) when there is nothing saved yet.
Future<void> exportAnnotations(
  BuildContext context, {
  required String fileName,
  required List<ExportEntry> entries,
}) async {
  if (entries.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.exportNothing)));
    return;
  }

  final format = await showAdaptiveSheet<ExportFormat>(
    context: context,
    backgroundColor: AppColors.sheetSurface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (sheetContext) {
      Widget tile(ExportFormat value, String label, String caption) => ListTile(
        title: Text(label, style: GoogleFonts.sora(fontSize: 15, color: AppColors.fg)),
        subtitle: Text(caption, style: GoogleFonts.sora(fontSize: 12, color: AppColors.fgMuted)),
        onTap: () => Navigator.of(sheetContext).pop(value),
      );
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                child: Text(
                  l10n.exportNotes,
                  style: GoogleFonts.sora(fontSize: 16, color: AppColors.fg, fontWeight: FontWeight.w600),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  l10n.exportNotesDescription,
                  style: GoogleFonts.sora(fontSize: 13, color: AppColors.fgMuted),
                ),
              ),
              tile(ExportFormat.markdown, l10n.exportMarkdown, l10n.exportMarkdownSubtitle),
              tile(ExportFormat.csv, l10n.exportCsv, l10n.exportCsvSubtitle),
            ],
          ),
        ),
      );
    },
  );
  if (format == null || !context.mounted) return;

  try {
    final dir = Directory('${(await getTemporaryDirectory()).path}/exports');
    if (!await dir.exists()) await dir.create(recursive: true);
    final ext = format == ExportFormat.markdown ? 'md' : 'csv';
    final mime = format == ExportFormat.markdown ? 'text/markdown' : 'text/csv';
    final body = format == ExportFormat.markdown
        ? AnnotationExporter.toMarkdown(entries, exportedAt: DateTime.now())
        : AnnotationExporter.toCsv(entries);
    final file = File('${dir.path}/${safeFileName(fileName)}.$ext');
    await file.writeAsString(body);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(file.path, mimeType: mime)],
      subject: fileName,
    ));
  } catch (e) {
    debugPrint('Export notes: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.exportFailed)));
    }
  }
}
