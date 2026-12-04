import 'dart:async';

import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/constants/asset_constants.dart';
import '../../application/session/reading_session.dart';
import '../../data/export/annotation_exporter.dart';
import '../../domain/entities/annotation.dart';
import '../../domain/entities/bookmark.dart';
import '../../domain/entities/locator.dart';
import '../utils/annotation_export_actions.dart';
import '../utils/saved_item_actions.dart';
import '../../domain/entities/nav_item.dart';
import '../../domain/entities/reader_preferences.dart';
import '../theme/reader_colors.dart';
import 'app_chrome.dart';

/// Chapters / Notes sheet for the sakura_epub-backed reader, laid out like
/// the Figma "opened_chapter" sheet. Shows the real chapter tree sakura_epub
/// parses from the book (nested entries collapse under their parent) and
/// the book's own notes/highlights - no fabricated page numbers.
class SakuraTocSheet extends StatefulWidget {
  final ReaderTheme theme;
  final List<NavItem> chapters;
  final ValueChanged<String> onNavigateToHref;

  /// Notes and highlights for this book, shown on the Notes tab.
  final List<Annotation> notes;

  /// Book metadata for the export's heading and file name. Optional because
  /// the sheet can be shown from places that only have the notes.
  final String? bookTitle;
  final String? author;

  /// Shown inline in a reader side pane: no fixed height, handle, close
  /// button or sheet corners, and choosing an item doesn't pop a route.
  final bool embedded;

  /// When given, the Notes tab follows this session live (notes and
  /// bookmarks) and each entry can be removed, with Undo.
  final ReadingSession? session;

  /// Runs after a highlight is removed or put back (redraw the page).
  final Future<void> Function()? onAnnotationsChanged;

  /// The chapter being read: marked as active and scrolled to the top of the
  /// list when the sheet opens.
  final String? currentHref;

  const SakuraTocSheet({
    super.key,
    required this.theme,
    required this.chapters,
    required this.onNavigateToHref,
    this.notes = const [],
    this.bookTitle,
    this.author,
    this.embedded = false,
    this.session,
    this.onAnnotationsChanged,
    this.currentHref,
  });

  @override
  State<SakuraTocSheet> createState() => _SakuraTocSheetState();
}

class _SakuraTocSheetState extends State<SakuraTocSheet> {
  ReaderColors get _colors => ReaderColors(widget.theme);
  Color get _sheetColor => _colors.sheet;
  Color get _handleColor => _colors.grip;

  int _tab = 0;
  final Set<NavItem> _expanded = {};
  StreamSubscription<Object?>? _sessionSub;
  // Swiped away and being removed; hidden at once so the list never shows them again mid-removal.
  final Set<String> _hidden = {};

  final _chapterScroll = ScrollController();

  /// The current chapter's place in the list: top-level index, and child index when nested.
  (int, int?)? _current;

  /// Row height (73) plus the divider under each top-level entry.
  static const double _rowHeight = 73;

  static String _path(String href) {
    var p = href.split('#').first;
    while (p.startsWith('./') || p.startsWith('/')) {
      p = p.substring(p.startsWith('./') ? 2 : 1);
    }
    return p;
  }

  static bool _samePlace(String a, String b) {
    final pa = _path(a), pb = _path(b);
    if (pa.isEmpty || pb.isEmpty) return false;
    return pa == pb || pa.endsWith('/$pb') || pb.endsWith('/$pa');
  }

  /// Finds [href] in the chapter tree: an exact match first, else the first entry in the same file.
  (int, int?)? _locate(String href) {
    (int, int?)? sameFile;
    for (final (i, item) in widget.chapters.indexed) {
      if (item.href == href) return (i, null);
      sameFile ??= _samePlace(item.href, href) ? (i, null) : null;
      for (final (j, child) in item.children.indexed) {
        if (child.href == href) return (i, j);
        sameFile ??= _samePlace(child.href, href) ? (i, j) : null;
      }
    }
    return sameFile;
  }

  bool _isCurrent(int index, [int? child]) => _current != null && _current!.$1 == index && _current!.$2 == child;

  void _findCurrent() {
    final href = widget.currentHref;
    _current = href == null || href.isEmpty ? null : _locate(href);
    final current = _current;
    if (current == null) return;
    final (i, j) = current;
    if (j != null) _expanded.add(widget.chapters[i]);
    // Put it at the top of the list without changing the order.
    final offset = i * (_rowHeight + 1) + (j == null ? 0 : (j + 1) * _rowHeight);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_chapterScroll.hasClients) return;
      final position = _chapterScroll.position;
      _chapterScroll.jumpTo(offset.clamp(0.0, position.maxScrollExtent));
    });
  }

  @override
  void didUpdateWidget(SakuraTocSheet old) {
    super.didUpdateWidget(old);
    // Chapters still loading when the sheet opened, or the place moved (side pane).
    if (old.currentHref != widget.currentHref || (old.chapters.isEmpty && widget.chapters.isNotEmpty)) {
      _findCurrent();
    }
  }

  @override
  void initState() {
    super.initState();
    _findCurrent();
    _sessionSub = widget.session?.stateStream.listen((state) {
      if (!mounted) return;
      final live = {for (final a in state.annotations) a.id, for (final b in state.bookmarks) b.id};
      setState(() => _hidden.removeWhere((id) => !live.contains(id)));
    });
  }

  @override
  void dispose() {
    _chapterScroll.dispose();
    _sessionSub?.cancel();
    super.dispose();
  }

  List<Annotation> get _annotations => widget.session?.state.annotations ?? widget.notes;
  List<Bookmark> get _bookmarks => widget.session?.state.bookmarks ?? const [];

  /// Where a saved place opens: exact text offset when known, else its CFI or href.
  static String _target(Locator l) {
    final chars = l.locations.charOffset;
    if (chars != null && l.href.isNotEmpty && !l.href.startsWith('epubcfi(')) {
      return '${l.href.split('#').first}#aread:$chars';
    }
    return l.locations.cfi ?? l.href;
  }

  void _go(String href) {
    if (!widget.embedded) Navigator.of(context).pop();
    widget.onNavigateToHref(href);
  }

  Future<void> _export() async {
    final title = widget.bookTitle?.trim() ?? '';
    final bookTitle = title.isEmpty ? l10n.exportFileName : title;
    final entries = [
      for (final note in widget.notes)
        ExportEntry.fromAnnotation(bookTitle: bookTitle, author: widget.author, annotation: note),
      for (final bookmark in widget.session?.state.bookmarks ?? const <Bookmark>[])
        ExportEntry.fromBookmark(bookTitle: bookTitle, author: widget.author, bookmark: bookmark),
    ];
    await exportAnnotations(
      context,
      fileName: l10n.exportFileNameForBook(bookTitle),
      entries: entries,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _sheet(context);
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.62,
      child: ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Builder(builder: _sheet),
        ),
      ),
    );
  }

  Widget _sheet(BuildContext context) {
    return Container(
      height: widget.embedded ? null : MediaQuery.of(context).size.height * 0.62,
      decoration: BoxDecoration(
        color: _sheetColor,
        borderRadius: widget.embedded ? null : BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 11),
          if (!widget.embedded)
          Center(
            child: Container(
              width: 75,
              height: 6,
              decoration: BoxDecoration(color: _handleColor, borderRadius: BorderRadius.circular(3)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 11, 23, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 121),
                          child: _tabButton(l10n.chapters, 0),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 121),
                          child: _tabButton(l10n.notes, 1),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: l10n.exportNotes,
                  onPressed: _export,
                  icon: Icon(Icons.ios_share_rounded, size: 20, color: _colors.muted),
                ),
                if (!widget.embedded)
                Semantics(
                  button: true,
                  child: GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: FigmaIcon(
                      AssetConstants.iconCloseCircle,
                      width: 48,
                      height: 48,
                      semanticLabel: l10n.close,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: _tab == 0 ? _buildChapters() : _buildNotes(),
            ),
          ),
        ],
      ),
    );
  }

  /// Sora 17 label with a 121x3 white underline when active.
  Widget _tabButton(String label, int index) {
    final selected = _tab == index;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _tab = index),
        child: SizedBox(
          width: double.infinity,
          height: 55,
          child: Column(
            children: [
              const SizedBox(height: 22),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 180),
                style: GoogleFonts.sora(
                  fontSize: 17,
                  height: 14 / 17,
                  letterSpacing: -0.34,
                  fontWeight: selected ? FontWeight.w400 : FontWeight.w300,
                  color: selected ? _colors.ink : _colors.faintText,
                ),
                child: Text(label),
              ),
              const Spacer(),
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 3,
                decoration: BoxDecoration(
                  color: selected ? _colors.ink : Colors.transparent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChapters() {
    if (widget.chapters.isEmpty) {
      return EmptyHint(l10n.loadingChapters, key: ValueKey('loading'));
    }
    return Scrollbar(
      key: const ValueKey('chapters'),
      thickness: 6,
      radius: const Radius.circular(3),
      controller: _chapterScroll,
      child: ListView.separated(
        controller: _chapterScroll,
        padding: const EdgeInsets.fromLTRB(23, 0, 22, 24),
        itemCount: widget.chapters.length,
        separatorBuilder: (_, _) => Divider(height: 1, thickness: 1, color: _colors.divider),
        itemBuilder: (context, index) => _buildTopLevel(widget.chapters[index], index),
      ),
    );
  }

  Widget _buildTopLevel(NavItem item, int index) {
    final expandable = item.children.isNotEmpty;
    final expanded = _expanded.contains(item);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _entry(
          title: item.title,
          subtitle: l10n.sectionLabel((index + 1).toString().padLeft(2, '0')),
          indent: 9,
          active: _isCurrent(index),
          onTap: () => _go(item.href),
          trailing: expandable
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => expanded ? _expanded.remove(item) : _expanded.add(item)),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: const FigmaIcon(AssetConstants.iconChevronDown, width: 12, height: 7.7),
                    ),
                  ),
                )
              : null,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: expanded
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, child) in item.children.indexed)
                      _entry(
                        title: child.title,
                        subtitle: l10n.sectionLabel('${(index + 1).toString().padLeft(2, '0')}.${i + 1}'),
                        indent: 42,
                        active: _isCurrent(index, i),
                        onTap: () => _go(child.href),
                      ),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  /// Title (Sora 15 white) over a white-50% subtitle, 73pt row.
  Widget _entry({
    required String title,
    required String subtitle,
    required double indent,
    required VoidCallback onTap,
    bool active = false,
    Widget? trailing,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            // The chapter being read: a lime bar at the left edge.
            SizedBox(
              width: indent,
              child: active
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 3,
                        height: 34,
                        decoration: BoxDecoration(
                          color: _colors.accent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    )
                  : null,
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title.isNotEmpty ? title : l10n.untitled,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.sora(
                      fontSize: 15,
                      height: 25 / 15,
                      color: active ? _colors.accent : _colors.ink,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: GoogleFonts.sora(fontSize: 15, height: 25 / 15, color: _colors.secondaryText),
                  ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  Future<void> _removeNote(BuildContext context, Annotation a) async {
    final session = widget.session;
    if (session == null) return;
    await removeAnnotationWithUndo(ScaffoldMessenger.of(context), session, a, onChanged: widget.onAnnotationsChanged);
  }

  Future<void> _removeBookmark(BuildContext context, Bookmark b) async {
    final session = widget.session;
    if (session == null) return;
    await removeBookmarkWithUndo(ScaffoldMessenger.of(context), session, b);
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(9, 8, 0, 4),
        child: Text(text, style: GoogleFonts.sora(fontSize: 12, color: _colors.faintText)),
      );

  Widget _removeButton(String tooltip, VoidCallback onPressed) => IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(Icons.delete_outline_rounded, size: 20, color: _colors.faintText),
      );

  Widget _buildNotes() {
    final notes = _annotations.where((a) => a.type != AnnotationType.bookmark && !_hidden.contains(a.id)).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final bookmarks = _bookmarks.where((b) => !_hidden.contains(b.id)).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final removable = widget.session != null;
    if (notes.isEmpty && bookmarks.isEmpty) {
      return EmptyHint(l10n.noNotesYetSelectTextWhile, key: ValueKey('no-notes'));
    }
    return Builder(
      key: const ValueKey('notes'),
      builder: (context) => ListView(
        padding: const EdgeInsets.fromLTRB(23, 0, 22, 24),
        children: [
          if (bookmarks.isNotEmpty) ...[
            _sectionLabel(l10n.bookmarksSection),
            for (final b in bookmarks)
              Dismissible(
                key: ValueKey('bm-${b.id}'),
                direction: removable ? DismissDirection.endToStart : DismissDirection.none,
                background: _swipeBackground(),
                onDismissed: (_) {
                  setState(() => _hidden.add(b.id));
                  _removeBookmark(context, b);
                },
                child: InkWell(
                  onTap: () => _go(_target(b.locator)),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(9, 6, 0, 6),
                    child: Row(
                      children: [
                        Icon(Icons.bookmark_rounded, size: 20, color: _colors.accent),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(b.title, style: GoogleFonts.sora(fontSize: 14, color: _colors.ink)),
                        ),
                        if (removable) _removeButton(l10n.removeBookmark, () => _removeBookmark(context, b)),
                      ],
                    ),
                  ),
                ),
              ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              _sectionLabel(l10n.highlightsSection),
            ],
          ],
          for (final a in notes) ...[
            Dismissible(
              key: ValueKey('note-${a.id}'),
              direction: removable ? DismissDirection.endToStart : DismissDirection.none,
              background: _swipeBackground(),
              onDismissed: (_) {
                setState(() => _hidden.add(a.id));
                _removeNote(context, a);
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _go(a.locator.locations.cfi ?? a.locator.href),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(9, 16, 0, 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '“${a.textQuote ?? ''}”',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.amethysta(fontSize: 16, height: 1.45, color: _colors.ink),
                            ),
                            if ((a.note ?? '').isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                a.note!,
                                style: GoogleFonts.sora(fontSize: 14, color: _colors.secondaryText),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (removable)
                        _removeButton(
                          (a.note ?? '').isNotEmpty ? l10n.removeNote : l10n.removeHighlight,
                          () => _removeNote(context, a),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Divider(height: 1, thickness: 1, color: _colors.divider),
          ],
        ],
      ),
    );
  }

  Widget _swipeBackground() => Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Colors.redAccent.withValues(alpha: 0.18),
        child: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
      );
}
