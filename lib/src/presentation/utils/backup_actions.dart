/// Settings actions for `.fourpage` backups: save a copy of notes, reading
/// progress and settings, or bring one back.
///
/// Book files are deliberately left out; see `FourpageBackup`.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../l10n/l10n.dart';
import '../../data/backup/fourpage_backup.dart';
import '../layout/adaptive_sheet.dart';
import '../state/app_preferences.dart';
import '../state/library_controller.dart';
import '../state/usage_tracker.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme_controller.dart';

/// Asks where to save the file, then writes notes, progress and settings.
Future<void> backupLibrary(BuildContext context) async {
  try {
    final bytes = await FourpageBackup.create();
    final now = DateTime.now();
    final date = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final uri = await FilePicker.saveFile(
      fileName: '${l10n.backupFileName} $date.${FourpageBackup.fileExtension}',
      bytes: bytes,
      mimeType: 'application/zip',
      dialogTitle: l10n.backupSaveTitle,
    );
    if (uri == null) return;
    if (context.mounted) _snack(context, l10n.backupDone);
  } catch (e) {
    debugPrint('Backup: $e');
    if (context.mounted) _snack(context, l10n.backupFailed, error: true);
  }
}

/// Picks a backup, asks merge or replace, then applies it and refreshes the
/// library and app settings.
Future<void> restoreBackup(BuildContext context) async {
  final PlatformFile? picked;
  try {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [FourpageBackup.fileExtension],
      dialogTitle: l10n.restorePickTitle,
    );
    picked = files.isEmpty ? null : files.first;
  } catch (e) {
    debugPrint('Restore: picker failed: $e');
    if (context.mounted) _snack(context, l10n.restoreFailed, error: true);
    return;
  }
  if (picked == null) return;

  final FourpageBackupData data;
  try {
    data = FourpageBackup.parse(await picked.readAsBytes());
  } on BackupFormatException catch (e) {
    if (!context.mounted) return;
    _snack(
      context,
      switch (e.problem) {
        BackupProblem.notBackup => l10n.restoreNotBackup,
        BackupProblem.newerVersion => l10n.restoreNewerVersion,
        BackupProblem.damaged => l10n.restoreDamaged,
      },
      error: true,
    );
    return;
  } catch (e) {
    debugPrint('Restore: could not read: $e');
    if (context.mounted) _snack(context, l10n.restoreDamaged, error: true);
    return;
  }

  if (data.totalCount == 0) {
    if (context.mounted) _snack(context, l10n.restoreNothing, error: true);
    return;
  }

  final replace = await _askMode(context, data);
  if (replace == null || !context.mounted) return;
  if (replace && !await _confirmReplace(context)) return;

  try {
    final summary = await FourpageBackup.restore(data, replace: replace);
    // Settings and per-book state are held in memory too, so re-read them.
    await AppPreferences.instance.reload();
    await AppThemeController.instance.reload();
    await LibraryController.instance.reloadAfterRestore();
    try {
      await UsageTracker.instance.applyReminderSettings();
    } catch (e) {
      debugPrint('Restore: reminder settings: $e');
    }
    if (!context.mounted) return;
    _snack(
      context,
      summary.total == 0 ? l10n.restoreNoChanges : l10n.restoreDone(summary.total),
      error: summary.total == 0,
    );
  } catch (e) {
    debugPrint('Restore: failed: $e');
    if (context.mounted) _snack(context, l10n.restoreFailed, error: true);
  }
}

/// Merge (false) or replace (true); null when the sheet is dismissed.
Future<bool?> _askMode(BuildContext context, FourpageBackupData data) {
  return showAdaptiveSheet<bool>(
    context: context,
    backgroundColor: AppColors.sheetSurface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (sheetContext) => SafeArea(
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
                l10n.restoreTitle,
                style: GoogleFonts.sora(fontSize: 16, color: AppColors.fg, fontWeight: FontWeight.w600),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                l10n.restoreSummary(data.savedItemCount, data.progress.length),
                style: GoogleFonts.sora(fontSize: 13, color: AppColors.fgMuted),
              ),
            ),
            ListTile(
              leading: Icon(Icons.merge_type_rounded, color: AppColors.fgMuted),
              title: Text(l10n.restoreMerge, style: GoogleFonts.sora(fontSize: 15, color: AppColors.fg)),
              subtitle: Text(
                l10n.restoreMergeSubtitle,
                style: GoogleFonts.sora(fontSize: 12, color: AppColors.fgMuted),
              ),
              onTap: () => Navigator.of(sheetContext).pop(false),
            ),
            ListTile(
              leading: const Icon(Icons.swap_horiz_rounded, color: Colors.redAccent),
              title: Text(l10n.restoreReplace, style: GoogleFonts.sora(fontSize: 15, color: Colors.redAccent)),
              subtitle: Text(
                l10n.restoreReplaceSubtitle,
                style: GoogleFonts.sora(fontSize: 12, color: AppColors.fgMuted),
              ),
              onTap: () => Navigator.of(sheetContext).pop(true),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<bool> _confirmReplace(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: AppColors.sheetSurface,
      title: Text(l10n.restoreReplaceTitle, style: GoogleFonts.sora(color: AppColors.fg, fontSize: 18)),
      content: Text(
        l10n.restoreReplaceBody,
        style: GoogleFonts.sora(color: AppColors.fgMuted, fontSize: 14, height: 1.45),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(l10n.cancel)),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
          child: Text(l10n.restoreReplaceConfirm),
        ),
      ],
    ),
  );
  return confirmed == true;
}

void _snack(BuildContext context, String text, {bool error = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.redAccent : AppColors.accentLime,
    ));
}
