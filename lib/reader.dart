import 'dart:async';
import 'dart:math' as math;

import 'package:epub_plus/epub_plus.dart' hide Image;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as paths;
import 'package:pdfrx/pdfrx.dart';

import 'storage.dart';

class BookReader extends StatefulWidget {
  const BookReader({super.key, required this.book});

  final LocalBook book;

  @override
  State<BookReader> createState() => _BookReaderState();
}

enum _Paper {
  light(
    'Light',
    Color(0xfffaf9f5),
    Color(0xfff1efe7),
    Color(0xff29241e),
    Color(0xff6b6359),
    Color(0xff21594a),
    Brightness.light,
  ),
  sepia(
    'Sepia',
    Color(0xfff3e6c9),
    Color(0xffe9d8b3),
    Color(0xff372b1c),
    Color(0xff725f46),
    Color(0xff7a4f23),
    Brightness.light,
  ),
  dark(
    'Dark',
    Color(0xff1e1d1c),
    Color(0xff282725),
    Color(0xffece4d7),
    Color(0xffa79e90),
    Color(0xff7bc4a8),
    Brightness.dark,
  ),
  black(
    'Black',
    Color(0xff0b0b0b),
    Color(0xff171717),
    Color(0xffdcd6cb),
    Color(0xff968f83),
    Color(0xff7bc4a8),
    Brightness.dark,
  );

  const _Paper(
    this.label,
    this.page,
    this.chrome,
    this.ink,
    this.muted,
    this.accent,
    this.brightness,
  );
  final String label;
  final Color page;
  final Color chrome;
  final Color ink;
  final Color muted;
  final Color accent;
  final Brightness brightness;
}

enum _FontStyle {
  serif('Serif', 'serif'),
  sans('Sans', 'sans-serif'),
  mono('Mono', 'monospace');

  const _FontStyle(this.label, this.family);
  final String label;
  final String family;
}

enum _MarginWidth {
  narrow('Narrow', 540, 36),
  standard('Standard', 680, 26),
  wide('Wide', 860, 18);

  const _MarginWidth(this.label, this.maxWidth, this.horizontalPadding);
  final String label;
  final double maxWidth;
  final double horizontalPadding;
}

enum _TextAlignOption {
  left('Left', TextAlign.start),
  justify('Justify', TextAlign.justify);

  const _TextAlignOption(this.label, this.align);
  final String label;
  final TextAlign align;
}

class _HighlightPalette {
  const _HighlightPalette(
    this.name,
    this.label,
    this.swatch,
    this.lightTint,
    this.darkTint,
  );

  final String name;
  final String label;
  final Color swatch;
  final Color lightTint;
  final Color darkTint;

  static const values = [
    _HighlightPalette(
      'yellow',
      'Yellow',
      Color(0xffe7c547),
      Color(0x80ffe57f),
      Color(0x59ffd54f),
    ),
    _HighlightPalette(
      'green',
      'Green',
      Color(0xff5fb37b),
      Color(0x669be7b0),
      Color(0x5269c989),
    ),
    _HighlightPalette(
      'blue',
      'Blue',
      Color(0xff5b9bd5),
      Color(0x669cc8f2),
      Color(0x5264a8e8),
    ),
    _HighlightPalette(
      'pink',
      'Pink',
      Color(0xffdb7a9b),
      Color(0x66f5a7c1),
      Color(0x52e07a9e),
    ),
  ];

  static _HighlightPalette byName(String name) =>
      values.where((item) => item.name == name).firstOrNull ?? values.first;
}

typedef _ReadingSpot = ({int section, double fraction, String label});

class _BookReaderState extends State<BookReader> {
  final _scroll = ScrollController();
  final _pdf = PdfViewerController();
  final _focusNode = FocusNode();
  final _recognizers = <TapGestureRecognizer>[];

  late final Future<void> _loading;
  late _EpubContents _epub;
  var _section = 0;
  var _htmlKey = GlobalKey();
  var _page = 1;
  var _initialPage = 1;
  var _totalPages = 0;
  double? _pdfResizeTop;
  double? _pdfAutoZoom;

  var _font = 20.0;
  var _lineHeight = 1.55;
  var _fontStyle = _FontStyle.serif;
  var _margins = _MarginWidth.standard;
  var _textAlign = _TextAlignOption.left;
  var _paper = _Paper.light;

  var _fraction = 0.0;
  var _restoring = false;
  var _resuming = true;
  var _distractionFree = false;
  String? _selectedText;
  String _lastHighlightColor = 'yellow';
  _ReadingSpot? _returnSpot;

  var _bookmarks = <ReaderBookmark>[];
  var _highlights = <ReaderHighlight>[];
  String? _cachedMarkup;
  int? _cachedMarkupSection;
  int _annotationsVersion = 0;
  int _cachedMarkupVersion = -1;

  Timer? _pending;
  Future<void> _writes = Future.value();
  Future<void> _annotationWrites = Future.value();
  List<PdfOutlineNode> _outline = [];

  bool get _isEpub => widget.book.format == 'EPUB';

  @override
  void initState() {
    super.initState();
    _loading = _load();
    _scroll.addListener(_scrolled);
    if (!_isEpub) _pdf.addListener(_pdfMoved);
  }

  Future<void> _load() async {
    final progress = await widget.book.readProgress();
    if (_isEpub) {
      final annotations = await widget.book.readAnnotations();
      _epub = await compute(_parseEpub, await widget.book.file.readAsBytes());
      _section = ((progress['section'] as int?) ?? 0).clamp(
        0,
        _epub.sections.length - 1,
      );
      _fraction = ((progress['offset'] as num?)?.toDouble() ?? 0).clamp(0, 1);
      _font = ((progress['font'] as num?)?.toDouble() ?? 20).clamp(14, 34);
      _lineHeight = ((progress['lineHeight'] as num?)?.toDouble() ?? 1.55)
          .clamp(1.2, 2.2);
      _fontStyle =
          _FontStyle.values
              .where((item) => item.name == progress['fontFamily'])
              .firstOrNull ??
          _FontStyle.serif;
      _margins =
          _MarginWidth.values
              .where((item) => item.name == progress['margins'])
              .firstOrNull ??
          _MarginWidth.standard;
      _textAlign =
          _TextAlignOption.values
              .where((item) => item.name == progress['align'])
              .firstOrNull ??
          _TextAlignOption.left;
      _paper =
          _Paper.values
              .where((paper) => paper.name == progress['paper'])
              .firstOrNull ??
          _Paper.light;
      _bookmarks = List.of(annotations.bookmarks);
      _highlights = List.of(annotations.highlights);
    } else {
      _initialPage = _page = (progress['page'] as int?) ?? 1;
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _restoreScroll({bool resuming = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if ((!resuming || _resuming) && _scroll.hasClients) {
        _restoring = true;
        _scroll.jumpTo(_fraction * _scroll.position.maxScrollExtent);
        _restoring = false;
      }
    });
  }

  void _refreshHtml({bool keepScroll = true}) {
    _htmlKey = GlobalKey();
    if (keepScroll) _restoreScroll();
  }

  void _scrolled() {
    if (_restoring || !_scroll.hasClients) return;
    _resuming = false;
    final max = _scroll.position.maxScrollExtent;
    final next = max > 0 ? (_scroll.offset / max).clamp(0.0, 1.0) : 0.0;
    final oldPercent = (_overallProgress * 100).round();
    final wasBookmarked = _currentBookmark != null;
    _fraction = next;
    final newPercent = (_overallProgress * 100).round();
    final isBookmarked = _currentBookmark != null;
    if ((oldPercent != newPercent || wasBookmarked != isBookmarked) &&
        mounted) {
      setState(() {});
    }
    _queueSave();
  }

  double get _overallProgress {
    if (!_isEpub || _epub.totalLength <= 0) return 0;
    final start = _epub.sectionStarts[_section];
    final length = _epub.sections[_section].length;
    return ((start + _fraction * length) / _epub.totalLength).clamp(0.0, 1.0);
  }

  String _chapterTitleFor(int section) {
    final matching = _epub.headings.where((h) => h.section == section);
    if (matching.isNotEmpty) return matching.first.title;
    for (final heading in _epub.headings.reversed) {
      if (heading.section <= section) return heading.title;
    }
    return 'Section ${section + 1}';
  }

  int _activeHeadingIndex() {
    final exact = _epub.headings.indexWhere((h) => h.section == _section);
    if (exact >= 0) return exact;
    for (var i = _epub.headings.length - 1; i >= 0; i--) {
      if (_epub.headings[i].section <= _section) return i;
    }
    return 0;
  }

  void _queueSave() {
    _pending?.cancel();
    _pending = Timer(const Duration(milliseconds: 350), _save);
  }

  void _save() {
    final state = _isEpub
        ? <String, Object>{
            'section': _section,
            'offset': _fraction,
            'progress': _overallProgress,
            'paper': _paper.name,
            'font': _font,
            'lineHeight': _lineHeight,
            'fontFamily': _fontStyle.name,
            'margins': _margins.name,
            'align': _textAlign.name,
          }
        : <String, Object>{'page': _page};
    _writes = _writes
        .then((_) => widget.book.writeProgress(state))
        .catchError((Object _) {});
  }

  void _saveAnnotations() {
    _annotationsVersion++;
    final snapshot = ReaderAnnotations(
      bookmarks: List.of(_bookmarks),
      highlights: List.of(_highlights),
    );
    _annotationWrites = _annotationWrites
        .then((_) => widget.book.writeAnnotations(snapshot))
        .catchError((Object _) {});
  }

  @override
  void dispose() {
    _pdf.removeListener(_pdfMoved);
    if (_pending?.isActive ?? false) {
      _pending!.cancel();
      _save();
    }
    _disposeRecognizers();
    _focusNode.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _pdfMoved() {
    final resizeTop = _pdfResizeTop;
    if (resizeTop == null || (_pdf.visibleRect.top - resizeTop).abs() < 0.01) {
      return;
    }
    _pdfResizeTop = null;
    scheduleMicrotask(() {
      if (mounted && _pdf.isReady) _pdfPageChanged(_pdf.pageNumber);
    });
  }

  void _pdfPageChanged(int? page) {
    if (!mounted || page == null || page == _page || _pdfResizeTop != null) {
      return;
    }
    setState(() => _page = page);
    _queueSave();
  }

  Future<void> _goToPdfPage(int page) async {
    await _pdf.goToPage(pageNumber: page);
    _pdfResizeTop = null;
    _pdfPageChanged(page);
  }

  void _jump(
    int section, {
    String? anchor,
    double fraction = 0,
    bool recordReturn = false,
  }) {
    final clampedSection = section.clamp(0, _epub.sections.length - 1);
    final clampedFraction = fraction.clamp(0.0, 1.0);
    if (recordReturn &&
        (clampedSection != _section ||
            (clampedFraction - _fraction).abs() > 0.08 ||
            (anchor != null && anchor.isNotEmpty))) {
      _returnSpot = (
        section: _section,
        fraction: _fraction,
        label: _chapterTitleFor(_section),
      );
    }
    _resuming = false;
    setState(() {
      _selectedText = null;
      _section = clampedSection;
      // Always use a fresh GlobalKey so flutter_html's AnchorKey._registry
      // attaches fresh anchor keys for same-section and cross-section jumps.
      _htmlKey = GlobalKey();
      _fraction = clampedFraction;
    });
    _restoreScroll();
    if (anchor != null && anchor.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final key = AnchorKey.forId(_htmlKey, anchor);
        if (key?.currentContext case final anchorContext?) {
          Scrollable.ensureVisible(anchorContext, alignment: 0.08);
        }
      });
    }
    _queueSave();
  }

  void _returnToPreviousSpot() {
    final spot = _returnSpot;
    if (spot == null) return;
    _returnSpot = null;
    _jump(spot.section, fraction: spot.fraction);
  }

  ReaderBookmark? get _currentBookmark {
    for (final bookmark in _bookmarks) {
      if (bookmark.section == _section &&
          (bookmark.fraction - _fraction).abs() < 0.06) {
        return bookmark;
      }
    }
    return null;
  }

  String _excerptAt(int section, double fraction) {
    final text = _epub.sections[section].plainText;
    if (text.isEmpty) return '';
    final center = (fraction * text.length).round().clamp(0, text.length);
    var start = math.max(0, center - 24);
    if (start > 0) {
      final space = text.indexOf(' ', start);
      if (space > 0 && space < start + 20) start = space + 1;
    }
    var end = math.min(text.length, start + 140);
    if (end < text.length) {
      final space = text.lastIndexOf(' ', end);
      if (space > start + 40) end = space;
    }
    final snippet = text.substring(start, end).trim();
    return '${start > 0 ? '…' : ''}$snippet${end < text.length ? '…' : ''}';
  }

  void _toggleBookmark() {
    final existing = _currentBookmark;
    if (existing != null) {
      setState(() => _bookmarks.removeWhere((item) => item.id == existing.id));
      _saveAnnotations();
      _showToast('Bookmark removed');
      return;
    }
    final now = DateTime.now();
    final bookmark = ReaderBookmark(
      id: 'bm-${now.microsecondsSinceEpoch}',
      section: _section,
      fraction: _fraction,
      chapterTitle: _chapterTitleFor(_section),
      excerpt: _excerptAt(_section, _fraction),
      createdAt: now,
    );
    setState(() => _bookmarks.insert(0, bookmark));
    _saveAnnotations();
    _showToast('Bookmarked ${_chapterTitleFor(_section)}');
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  int _findOccurrenceInSection(String selected) {
    final needle = _normalizeWhitespace(selected);
    if (needle.isEmpty) return 0;
    final haystack = _epub.sections[_section].plainText;
    final matches = <int>[];
    var index = 0;
    while (true) {
      final found = haystack.indexOf(needle, index);
      if (found < 0) break;
      matches.add(found);
      index = found + needle.length;
    }
    if (matches.length <= 1) return 0;
    final targetPos = (_fraction * haystack.length).round();
    var bestIndex = 0;
    var bestDistance = (matches.first - targetPos).abs();
    for (var i = 1; i < matches.length; i++) {
      final distance = (matches[i] - targetPos).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  Future<void> _createHighlight(
    String rawText, {
    String? color,
    bool openNoteEditor = false,
  }) async {
    final text = _normalizeWhitespace(rawText);
    if (text.isEmpty) return;
    final chosenColor = color ?? _lastHighlightColor;
    _lastHighlightColor = chosenColor;
    final now = DateTime.now();
    final highlight = ReaderHighlight(
      id: 'h-${now.microsecondsSinceEpoch}',
      section: _section,
      text: text,
      occurrence: _findOccurrenceInSection(text),
      color: chosenColor,
      chapterTitle: _chapterTitleFor(_section),
      fraction: _fraction,
      createdAt: now,
      updatedAt: now,
    );
    setState(() {
      _highlights.insert(0, highlight);
      _selectedText = null;
      _refreshHtml();
    });
    _saveAnnotations();
    if (openNoteEditor) {
      await _editHighlightSheet(highlight);
    } else {
      _showToast('Passage highlighted');
    }
  }

  void _openHighlightById(String id) {
    final highlight = _highlights.where((h) => h.id == id).firstOrNull;
    if (highlight != null) {
      unawaited(_editHighlightSheet(highlight));
    }
  }

  Future<void> _editHighlightSheet(ReaderHighlight initial) async {
    final theme = _sheetTheme(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: _paper.chrome,
      builder: (sheetContext) => Theme(
        data: theme,
        child: _HighlightNoteSheet(
          initial: initial,
          paper: _paper,
          onDelete: () {
            setState(() {
              _highlights.removeWhere((h) => h.id == initial.id);
              _refreshHtml();
            });
            _saveAnnotations();
            Navigator.pop(sheetContext);
            _showToast('Highlight removed');
          },
          onSave: (color, note) {
            _lastHighlightColor = color;
            final updated = initial.copyWith(
              color: color,
              note: note,
              updatedAt: DateTime.now(),
            );
            setState(() {
              final idx = _highlights.indexWhere((h) => h.id == initial.id);
              if (idx >= 0) _highlights[idx] = updated;
              _refreshHtml();
            });
            _saveAnnotations();
            Navigator.pop(sheetContext);
          },
        ),
      ),
    );
  }

  ThemeData _sheetTheme(BuildContext context) {
    final base = Theme.of(context);
    final scheme = ColorScheme.fromSeed(
      seedColor: _paper.accent,
      brightness: _paper.brightness,
      surface: _paper.chrome,
    );
    return base.copyWith(
      brightness: _paper.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: _paper.chrome,
      dividerColor: _paper.muted.withValues(alpha: 0.25),
      textTheme: base.textTheme.apply(
        bodyColor: _paper.ink,
        displayColor: _paper.ink,
      ),
      iconTheme: IconThemeData(color: _paper.ink),
      listTileTheme: ListTileThemeData(
        textColor: _paper.ink,
        iconColor: _paper.muted,
        selectedColor: _paper.accent,
        selectedTileColor: _paper.accent.withValues(alpha: 0.12),
      ),
      chipTheme: ChipThemeData(
        color: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? _paper.accent
              : _paper.page,
        ),
        checkmarkColor: _paper.page,
        side: BorderSide(color: _paper.muted.withValues(alpha: 0.35)),
        labelStyle: TextStyle(
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? _paper.page
                : _paper.ink,
          ),
          fontWeight: FontWeight.w500,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Future<void> _openReaderPanel({int initialTab = 0}) async {
    final theme = _sheetTheme(context);
    final activeHeading = _activeHeadingIndex();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: _paper.chrome,
      builder: (sheetContext) => Theme(
        data: theme,
        child: FractionallySizedBox(
          heightFactor: 0.78,
          child: DefaultTabController(
            length: 3,
            initialIndex: initialTab,
            child: StatefulBuilder(
              builder: (context, refresh) => SafeArea(
                child: Column(
                  children: [
                    TabBar(
                      labelColor: _paper.accent,
                      unselectedLabelColor: _paper.muted,
                      indicatorColor: _paper.accent,
                      tabs: [
                        const Tab(text: 'Contents'),
                        Tab(
                          text: _bookmarks.isEmpty
                              ? 'Bookmarks'
                              : 'Bookmarks (${_bookmarks.length})',
                        ),
                        Tab(
                          text: _highlights.isEmpty
                              ? 'Notes'
                              : 'Notes (${_highlights.length})',
                        ),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          _tocTab(sheetContext, activeHeading),
                          _bookmarksTab(sheetContext, refresh),
                          _highlightsTab(sheetContext, refresh),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tocTab(BuildContext sheetContext, int activeHeading) {
    final bookmarkSections = {for (final b in _bookmarks) b.section};
    final highlightSections = {for (final h in _highlights) h.section};
    return _AutoScrollTocList(
      initialIndex: activeHeading,
      itemCount: _epub.headings.length,
      itemBuilder: (context, index) {
        final heading = _epub.headings[index];
        final isSelected = index == activeHeading;
        final hasBm = bookmarkSections.contains(heading.section);
        final hasHl = highlightSections.contains(heading.section);
        return ListTile(
          contentPadding: EdgeInsets.only(
            left: 24 + heading.depth * 14.0,
            right: 20,
          ),
          selected: isSelected,
          title: Text(
            heading.title,
            style: TextStyle(
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
          trailing: (hasBm || hasHl)
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasBm)
                      Icon(Icons.bookmark, size: 16, color: _paper.accent),
                    if (hasHl)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Icon(
                          Icons.border_color,
                          size: 15,
                          color: _paper.muted,
                        ),
                      ),
                  ],
                )
              : null,
          onTap: () {
            Navigator.pop(sheetContext);
            _jump(heading.section, anchor: heading.anchor, recordReturn: true);
          },
        );
      },
    );
  }

  Widget _bookmarksTab(
    BuildContext sheetContext,
    void Function(void Function()) refresh,
  ) {
    if (_bookmarks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No bookmarks yet. Tap the bookmark icon in the toolbar to save your place.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _paper.muted),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _bookmarks.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final bm = _bookmarks[index];
        final pct = _progressPercentFor(bm.section, bm.fraction);
        return ListTile(
          leading: Icon(Icons.bookmark, color: _paper.accent),
          title: Text(
            bm.chapterTitle.isEmpty
                ? 'Section ${bm.section + 1}'
                : bm.chapterTitle,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (bm.excerpt.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    bm.excerpt,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: _paper.muted),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '$pct% · ${_formatDate(bm.createdAt)}',
                  style: TextStyle(fontSize: 12, color: _paper.muted),
                ),
              ),
            ],
          ),
          trailing: IconButton(
            tooltip: 'Remove bookmark',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: () {
              setState(
                () => _bookmarks.removeWhere((item) => item.id == bm.id),
              );
              _saveAnnotations();
              refresh(() {});
            },
          ),
          onTap: () {
            Navigator.pop(sheetContext);
            _jump(bm.section, fraction: bm.fraction, recordReturn: true);
          },
        );
      },
    );
  }

  Widget _highlightsTab(
    BuildContext sheetContext,
    void Function(void Function()) refresh,
  ) {
    if (_highlights.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No highlights or notes yet. Select any passage while reading to highlight or add a margin note.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _paper.muted),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _highlights.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final hl = _highlights[index];
        final swatch = _HighlightPalette.byName(hl.color).swatch;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 6,
          ),
          leading: Container(
            width: 6,
            height: 44,
            decoration: BoxDecoration(
              color: swatch,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          title: Text(
            '“${hl.text}”',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (hl.note.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(hl.note, style: TextStyle(color: _paper.ink)),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${hl.chapterTitle.isEmpty ? 'Section ${hl.section + 1}' : hl.chapterTitle} · ${_formatDate(hl.updatedAt)}',
                  style: TextStyle(fontSize: 12, color: _paper.muted),
                ),
              ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Edit note',
                icon: const Icon(Icons.edit_outlined, size: 19),
                onPressed: () {
                  Navigator.pop(sheetContext);
                  unawaited(_editHighlightSheet(hl));
                },
              ),
              IconButton(
                tooltip: 'Delete highlight',
                icon: const Icon(Icons.delete_outline, size: 19),
                onPressed: () {
                  setState(() {
                    _highlights.removeWhere((item) => item.id == hl.id);
                    _refreshHtml();
                  });
                  _saveAnnotations();
                  refresh(() {});
                },
              ),
            ],
          ),
          onTap: () {
            Navigator.pop(sheetContext);
            _jump(
              hl.section,
              anchor: 'hl-${hl.id}',
              fraction: hl.fraction,
              recordReturn: true,
            );
          },
        );
      },
    );
  }

  Future<void> _openSearch() async {
    final theme = _sheetTheme(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: _paper.chrome,
      builder: (sheetContext) => Theme(
        data: theme,
        child: FractionallySizedBox(
          heightFactor: 0.78,
          child: _SearchSheet(
            paper: _paper,
            search: _searchBook,
            chapterTitle: _chapterTitleFor,
            onSelect: (hit) {
              Navigator.pop(sheetContext);
              _jump(hit.section, fraction: hit.fraction, recordReturn: true);
            },
          ),
        ),
      ),
    );
  }

  List<_SearchHit> _searchBook(String query) {
    final needle = query.toLowerCase();
    final hits = <_SearchHit>[];
    for (var s = 0; s < _epub.sections.length && hits.length < 100; s++) {
      final text = _epub.sections[s].plainText;
      final lower = text.toLowerCase();
      var start = 0;
      while (hits.length < 100) {
        final idx = lower.indexOf(needle, start);
        if (idx < 0) break;
        final beforeStart = math.max(0, idx - 45);
        final afterEnd = math.min(text.length, idx + needle.length + 65);
        hits.add((
          section: s,
          fraction: text.isEmpty ? 0 : (idx / text.length).clamp(0.0, 1.0),
          before:
              '${beforeStart > 0 ? '…' : ''}${text.substring(beforeStart, idx)}',
          match: text.substring(idx, idx + needle.length),
          after:
              '${text.substring(idx + needle.length, afterEnd)}${afterEnd < text.length ? '…' : ''}',
        ));
        start = idx + needle.length;
      }
    }
    return hits;
  }

  int _progressPercentFor(int section, double fraction) {
    if (_epub.totalLength <= 0) return 0;
    final clamped = section.clamp(0, _epub.sections.length - 1);
    final pos =
        _epub.sectionStarts[clamped] +
        fraction * _epub.sections[clamped].length;
    return ((pos / _epub.totalLength) * 100).round().clamp(0, 100);
  }

  String _formatDate(DateTime date) {
    if (date.millisecondsSinceEpoch == 0) return '';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${date.day}';
  }

  void _readerOptions() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: _paper.chrome,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          final theme = _sheetTheme(context);
          return Theme(
            data: theme,
            child: ColoredBox(
              color: _paper.chrome,
              child: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Reading appearance',
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: _paper.ink,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text('Theme', style: TextStyle(color: _paper.muted)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final paper in _Paper.values)
                            ChoiceChip(
                              avatar: CircleAvatar(
                                backgroundColor: paper.page,
                                child: Container(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: paper.ink.withValues(alpha: 0.4),
                                    ),
                                  ),
                                ),
                              ),
                              label: Text(paper.label),
                              selected: _paper == paper,
                              onSelected: (_) {
                                setState(() {
                                  _paper = paper;
                                  _refreshHtml();
                                });
                                refresh(() {});
                                _queueSave();
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text('Typeface', style: TextStyle(color: _paper.muted)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final style in _FontStyle.values)
                            ChoiceChip(
                              label: Text(
                                style.label,
                                style: TextStyle(fontFamily: style.family),
                              ),
                              selected: _fontStyle == style,
                              onSelected: (_) {
                                setState(() {
                                  _fontStyle = style;
                                  _refreshHtml();
                                });
                                refresh(() {});
                                _queueSave();
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Text(
                            'Text size · ${_font.round()}',
                            style: TextStyle(color: _paper.ink),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: 'Decrease text size',
                            onPressed: _font > 14
                                ? () {
                                    setState(() {
                                      _font = (_font - 2).clamp(14, 34);
                                      _refreshHtml();
                                    });
                                    refresh(() {});
                                    _queueSave();
                                  }
                                : null,
                            icon: const Icon(Icons.remove),
                          ),
                          IconButton(
                            tooltip: 'Increase text size',
                            onPressed: _font < 34
                                ? () {
                                    setState(() {
                                      _font = (_font + 2).clamp(14, 34);
                                      _refreshHtml();
                                    });
                                    refresh(() {});
                                    _queueSave();
                                  }
                                : null,
                            icon: const Icon(Icons.add),
                          ),
                        ],
                      ),
                      Slider(
                        value: _font,
                        min: 14,
                        max: 34,
                        divisions: 10,
                        onChanged: (value) {
                          setState(() {
                            _font = value;
                            _refreshHtml();
                          });
                          refresh(() {});
                          _queueSave();
                        },
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Line spacing · ${_lineHeight.toStringAsFixed(2)}',
                        style: TextStyle(color: _paper.ink),
                      ),
                      Slider(
                        value: _lineHeight,
                        min: 1.2,
                        max: 2.2,
                        divisions: 10,
                        onChanged: (value) {
                          setState(() {
                            _lineHeight = value;
                            _refreshHtml();
                          });
                          refresh(() {});
                          _queueSave();
                        },
                      ),
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Margins',
                                  style: TextStyle(color: _paper.muted),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final margin in _MarginWidth.values)
                                      ChoiceChip(
                                        label: Text(margin.label),
                                        selected: _margins == margin,
                                        onSelected: (_) {
                                          setState(() {
                                            _margins = margin;
                                            _refreshHtml();
                                          });
                                          refresh(() {});
                                          _queueSave();
                                        },
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Alignment',
                                style: TextStyle(color: _paper.muted),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                children: [
                                  for (final align in _TextAlignOption.values)
                                    ChoiceChip(
                                      label: Text(align.label),
                                      selected: _textAlign == align,
                                      onSelected: (_) {
                                        setState(() {
                                          _textAlign = align;
                                          _refreshHtml();
                                        });
                                        refresh(() {});
                                        _queueSave();
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _pdfContents() async {
    List<Widget> items(List<PdfOutlineNode> nodes, int depth) => [
      for (final node in nodes) ...[
        ListTile(
          contentPadding: EdgeInsets.only(left: 24 + depth * 14.0, right: 20),
          title: Text(node.title),
          enabled: node.dest != null,
          onTap: () {
            Navigator.pop(context);
            unawaited(_pdf.goToDest(node.dest));
          },
        ),
        ...items(node.children, depth + 1),
      ],
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => _Contents(children: items(_outline, 0)),
    );
  }

  void _adjustFont(double delta) {
    final next = (_font + delta).clamp(14.0, 34.0);
    if (next == _font) return;
    setState(() {
      _font = next;
      _refreshHtml();
    });
    _queueSave();
  }

  void _resetFont() {
    if (_font == 20.0) return;
    setState(() {
      _font = 20.0;
      _refreshHtml();
    });
    _queueSave();
  }

  bool _hasFocusedControl(FocusNode readerNode) {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus == readerNode) return false;
    final ctx = focus.context;
    if (ctx == null) return false;
    return ctx.findAncestorWidgetOfExactType<IconButton>() != null ||
        ctx.findAncestorWidgetOfExactType<ButtonStyleButton>() != null ||
        ctx.findAncestorWidgetOfExactType<PopupMenuButton<String>>() != null ||
        ctx.findAncestorWidgetOfExactType<TextField>() != null;
  }

  KeyEventResult _handleKey(
    FocusNode node,
    KeyEvent event, {
    required bool ready,
  }) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final ctrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    if (key == LogicalKeyboardKey.escape) {
      if (_distractionFree) {
        setState(() => _distractionFree = false);
      } else {
        unawaited(Navigator.maybePop(context));
      }
      return KeyEventResult.handled;
    }
    if ((alt && key == LogicalKeyboardKey.arrowLeft) ||
        (HardwareKeyboard.instance.isMetaPressed &&
            key == LogicalKeyboardKey.bracketLeft)) {
      unawaited(Navigator.maybePop(context));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space && _hasFocusedControl(node)) {
      return KeyEventResult.ignored;
    }
    if (!ready) return KeyEventResult.ignored;

    if (!_isEpub) {
      if (key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.pageDown ||
          (key == LogicalKeyboardKey.space && !shift)) {
        if (_page < _totalPages) {
          _goToPdfPage(_page + 1);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.pageUp ||
          (key == LogicalKeyboardKey.space && shift)) {
        if (_totalPages > 0 && _page > 1) {
          _goToPdfPage(_page - 1);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      if (!ctrlOrMeta &&
          !alt &&
          key == LogicalKeyboardKey.keyT &&
          _outline.isNotEmpty) {
        _pdfContents();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (ctrlOrMeta && key == LogicalKeyboardKey.keyF) {
      unawaited(_openSearch());
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta && key == LogicalKeyboardKey.keyB) {
      _toggleBookmark();
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta &&
        (key == LogicalKeyboardKey.equal ||
            key == LogicalKeyboardKey.add ||
            key == LogicalKeyboardKey.numpadAdd)) {
      _adjustFont(2);
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta &&
        (key == LogicalKeyboardKey.minus ||
            key == LogicalKeyboardKey.numpadSubtract)) {
      _adjustFont(-2);
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta &&
        (key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0)) {
      _resetFont();
      return KeyEventResult.handled;
    }
    if (!ctrlOrMeta && !alt && key == LogicalKeyboardKey.keyT) {
      unawaited(_openReaderPanel(initialTab: 0));
      return KeyEventResult.handled;
    }
    if (!ctrlOrMeta && !alt && key == LogicalKeyboardKey.keyA) {
      _readerOptions();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown ||
        (key == LogicalKeyboardKey.space && !shift)) {
      _scrollByViewport(0.85);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp ||
        (key == LogicalKeyboardKey.space && shift)) {
      _scrollByViewport(-0.85);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _scrollByViewport(0.2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _scrollByViewport(-0.2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight &&
        _section + 1 < _epub.sections.length) {
      _jump(_section + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft && _section > 0) {
      _jump(_section - 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _scrollByViewport(double factor) {
    if (!_scroll.hasClients) return;
    final delta = _scroll.position.viewportDimension * factor;
    final target = (_scroll.offset + delta).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    unawaited(
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  String _markupWithHighlights(int section) {
    if (_cachedMarkupSection == section &&
        _cachedMarkupVersion == _annotationsVersion &&
        _cachedMarkup != null) {
      return _cachedMarkup!;
    }
    final sectionHighlights = _highlights
        .where((h) => h.section == section)
        .toList();
    final markup = _injectHighlights(
      _epub.sections[section].markup,
      sectionHighlights,
    );
    _cachedMarkupSection = section;
    _cachedMarkupVersion = _annotationsVersion;
    _cachedMarkup = markup;
    return markup;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _loading,
    builder: (context, snapshot) {
      final ready =
          snapshot.connectionState == ConnectionState.done &&
          !snapshot.hasError;
      final themedChrome = ready && _isEpub;
      final bg = themedChrome ? _paper.page : null;
      final barBg = themedChrome ? _paper.chrome : null;
      final barFg = themedChrome ? _paper.ink : null;
      final bookmarked = themedChrome && _currentBookmark != null;

      return LayoutBuilder(
        builder: (context, constraints) {
          final compactAppBar = constraints.maxWidth < 520;

          return Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: (node, event) => _handleKey(node, event, ready: ready),
            child: Scaffold(
              backgroundColor: bg,
              appBar: (_distractionFree && themedChrome)
                  ? null
                  : AppBar(
                      backgroundColor: barBg,
                      foregroundColor: barFg,
                      iconTheme: barFg != null
                          ? IconThemeData(color: barFg)
                          : null,
                      title: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (themedChrome)
                            Text(
                              '${_chapterTitleFor(_section)} · ${(_overallProgress * 100).round().clamp(0, 100)}%',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: _paper.muted,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                        ],
                      ),
                      actions: [
                        if (ready && _isEpub && !compactAppBar)
                          IconButton(
                            tooltip: 'Search in book',
                            icon: const Icon(Icons.search),
                            onPressed: _openSearch,
                          ),
                        if (ready && _isEpub && !compactAppBar)
                          IconButton(
                            tooltip: bookmarked
                                ? 'Remove bookmark'
                                : 'Add bookmark',
                            icon: Icon(
                              bookmarked
                                  ? Icons.bookmark
                                  : Icons.bookmark_border,
                              color: bookmarked ? _paper.accent : barFg,
                            ),
                            onPressed: _toggleBookmark,
                          ),
                        if (ready && (_isEpub || _outline.isNotEmpty))
                          IconButton(
                            tooltip: 'Table of contents',
                            icon: const Icon(Icons.toc),
                            onPressed: _isEpub
                                ? () => _openReaderPanel(initialTab: 0)
                                : _pdfContents,
                          ),
                        if (ready && _isEpub)
                          IconButton(
                            tooltip: 'Reading appearance',
                            icon: const Icon(Icons.text_fields),
                            onPressed: _readerOptions,
                          ),
                        if (ready && _isEpub && !compactAppBar)
                          IconButton(
                            tooltip: 'Distraction-free mode',
                            icon: const Icon(Icons.fullscreen),
                            onPressed: () =>
                                setState(() => _distractionFree = true),
                          ),
                        if (ready && _isEpub && compactAppBar)
                          PopupMenuButton<String>(
                            tooltip: 'More reader actions',
                            icon: const Icon(Icons.more_vert),
                            onSelected: (action) {
                              switch (action) {
                                case 'search':
                                  unawaited(_openSearch());
                                case 'bookmark':
                                  _toggleBookmark();
                                case 'fullscreen':
                                  setState(() => _distractionFree = true);
                              }
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'search',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.search),
                                  title: Text('Search in book'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'bookmark',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    bookmarked
                                        ? Icons.bookmark
                                        : Icons.bookmark_border,
                                  ),
                                  title: Text(
                                    bookmarked
                                        ? 'Remove bookmark'
                                        : 'Add bookmark',
                                  ),
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'fullscreen',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.fullscreen),
                                  title: Text('Distraction-free mode'),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
              body: snapshot.hasError
                  ? const Center(
                      child: Text(
                        'This book could not be opened. It may be damaged or protected by DRM.',
                      ),
                    )
                  : !ready
                  ? const Center(child: CircularProgressIndicator())
                  : _isEpub
                  ? _epubView()
                  : _pdfView(),
            ),
          );
        },
      );
    },
  );

  Widget _epubView() {
    final item = _epub.sections[_section];
    final markup = _markupWithHighlights(_section);
    _disposeRecognizers();
    final isDark = _paper.brightness == Brightness.dark;
    final pct = (_overallProgress * 100).round().clamp(0, 100);

    final content = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (_resuming && notification.depth == 0) {
          _restoreScroll(resuming: true);
          WidgetsBinding.instance.ensureVisualUpdate();
        }
        return false;
      },
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: EdgeInsets.symmetric(
            horizontal: _margins.horizontalPadding,
            vertical: _distractionFree ? 36 : 24,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _margins.maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DefaultTextStyle(
                    style: TextStyle(
                      color: _paper.ink,
                      fontSize: _font,
                      fontFamily: _fontStyle.family,
                      height: _lineHeight,
                    ),
                    child: SelectionArea(
                      onSelectionChanged: (content) {
                        final text = content?.plainText.trim();
                        final next = (text != null && text.isNotEmpty)
                            ? text
                            : null;
                        if (next != _selectedText) {
                          setState(() => _selectedText = next);
                        }
                      },
                      contextMenuBuilder: (context, selectableRegionState) {
                        final items = List<ContextMenuButtonItem>.from(
                          selectableRegionState.contextMenuButtonItems,
                        );
                        final selected = _selectedText;
                        if (selected != null && selected.isNotEmpty) {
                          items.insertAll(0, [
                            ContextMenuButtonItem(
                              label: 'Highlight',
                              onPressed: () {
                                ContextMenuController.removeAny();
                                selectableRegionState.clearSelection();
                                unawaited(_createHighlight(selected));
                              },
                            ),
                            ContextMenuButtonItem(
                              label: 'Add note',
                              onPressed: () {
                                ContextMenuController.removeAny();
                                selectableRegionState.clearSelection();
                                unawaited(
                                  _createHighlight(
                                    selected,
                                    openNoteEditor: true,
                                  ),
                                );
                              },
                            ),
                          ]);
                        }
                        return AdaptiveTextSelectionToolbar.buttonItems(
                          anchors: selectableRegionState.contextMenuAnchors,
                          buttonItems: items,
                        );
                      },
                      child: Html(
                        key: ObjectKey(_htmlKey),
                        anchorKey: _htmlKey,
                        data: markup,
                        style: {
                          'body': Style(
                            color: _paper.ink,
                            fontSize: FontSize(_font),
                            fontFamily: _fontStyle.family,
                            lineHeight: LineHeight(_lineHeight),
                            textAlign: _textAlign.align,
                            margin: Margins.zero,
                            padding: HtmlPaddings.zero,
                          ),
                          'p': Style(
                            color: _paper.ink,
                            margin: Margins.only(bottom: _font * 0.65),
                            textAlign: _textAlign.align,
                          ),
                          'h1': Style(
                            color: _paper.ink,
                            fontSize: FontSize(_font * 1.45),
                            fontWeight: FontWeight.w700,
                            lineHeight: const LineHeight(1.25),
                            margin: Margins.only(top: 12, bottom: 16),
                          ),
                          'h2': Style(
                            color: _paper.ink,
                            fontSize: FontSize(_font * 1.25),
                            fontWeight: FontWeight.w700,
                            lineHeight: const LineHeight(1.3),
                            margin: Margins.only(top: 14, bottom: 12),
                          ),
                          'h3': Style(
                            color: _paper.ink,
                            fontSize: FontSize(_font * 1.12),
                            fontWeight: FontWeight.w600,
                            margin: Margins.only(top: 12, bottom: 10),
                          ),
                          'blockquote': Style(
                            color: _paper.muted,
                            fontStyle: FontStyle.italic,
                            margin: Margins.symmetric(
                              vertical: 12,
                              horizontal: 8,
                            ),
                            padding: HtmlPaddings.only(left: 14),
                            border: Border(
                              left: BorderSide(
                                color: _paper.accent.withValues(alpha: 0.55),
                                width: 3,
                              ),
                            ),
                          ),
                          'pre': Style(
                            color: _paper.ink,
                            fontFamily: 'monospace',
                            fontSize: FontSize(_font * 0.88),
                            backgroundColor: _paper.chrome,
                            padding: HtmlPaddings.all(12),
                          ),
                          'code': Style(
                            color: _paper.ink,
                            fontFamily: 'monospace',
                            fontSize: FontSize(_font * 0.88),
                          ),
                          'hr': Style(
                            margin: Margins.symmetric(vertical: 20),
                            border: Border(
                              bottom: BorderSide(
                                color: _paper.muted.withValues(alpha: 0.35),
                              ),
                            ),
                          ),
                          'a': Style(
                            color: _paper.accent,
                            textDecoration: TextDecoration.underline,
                            textDecorationColor: _paper.accent.withValues(
                              alpha: 0.65,
                            ),
                          ),
                        },
                        extensions: [
                          TagExtension(
                            tagsToExtend: const {'img'},
                            builder: (context) {
                              final bytes =
                                  _epub.images[_assetPath(
                                    item.path,
                                    context.attributes['src'],
                                  )];
                              return bytes == null
                                  ? const SizedBox.shrink()
                                  : Center(
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 12,
                                        ),
                                        child: Image.memory(
                                          bytes,
                                          fit: BoxFit.contain,
                                          errorBuilder: (_, _, _) =>
                                              const SizedBox.shrink(),
                                        ),
                                      ),
                                    );
                            },
                          ),
                          TagExtension.inline(
                            tagsToExtend: const {'mark'},
                            builder: (extContext) {
                              final id = extContext.attributes['data-hl'];
                              final palette = _HighlightPalette.byName(
                                extContext.attributes['data-color'] ?? 'yellow',
                              );
                              final hasNote =
                                  extContext.attributes['data-has-note'] == '1';
                              TapGestureRecognizer? recognizer;
                              if (id != null) {
                                recognizer = TapGestureRecognizer()
                                  ..onTap = () => _openHighlightById(id);
                                _recognizers.add(recognizer);
                              }
                              return TextSpan(
                                text: extContext.element?.text ?? '',
                                style: TextStyle(
                                  backgroundColor: isDark
                                      ? palette.darkTint
                                      : palette.lightTint,
                                  decoration: hasNote
                                      ? TextDecoration.underline
                                      : null,
                                  decorationStyle: hasNote
                                      ? TextDecorationStyle.dotted
                                      : null,
                                  decorationColor: _paper.accent,
                                ),
                                recognizer: recognizer,
                              );
                            },
                          ),
                        ],
                        onLinkTap: (href, _, _) {
                          final link = Uri.tryParse(href ?? '');
                          final path = _assetPath(item.path, href);
                          final index = _epub.sections.indexWhere(
                            (section) => section.path == path,
                          );
                          if (index >= 0) {
                            _jump(
                              index,
                              anchor: link?.fragment,
                              recordReturn: true,
                            );
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 36),
                  _chapterFooter(),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return ColoredBox(
      color: _paper.page,
      child: Stack(
        children: [
          Column(
            children: [
              if (!_distractionFree)
                LinearProgressIndicator(
                  value: _overallProgress,
                  minHeight: 2.5,
                  backgroundColor: _paper.chrome,
                  valueColor: AlwaysStoppedAnimation(_paper.accent),
                ),
              Expanded(child: content),
              if (_selectedText != null) _selectionActionBar(),
              if (!_distractionFree)
                _epubBottomBar(pct)
              else
                const SizedBox.shrink(),
            ],
          ),
          if (_returnSpot != null && !_distractionFree)
            Positioned(
              left: 16,
              bottom: 64,
              child: ActionChip(
                backgroundColor: _paper.chrome,
                side: BorderSide(color: _paper.muted.withValues(alpha: 0.35)),
                avatar: Icon(Icons.undo, size: 16, color: _paper.accent),
                label: Text(
                  'Back to ${_returnSpot!.label}',
                  style: TextStyle(color: _paper.ink, fontSize: 12),
                ),
                onPressed: _returnToPreviousSpot,
              ),
            ),
          if (_distractionFree)
            Positioned(
              top: 12,
              right: 12,
              child: SafeArea(
                child: Material(
                  color: _paper.chrome.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(20),
                  elevation: 1,
                  child: IconButton(
                    tooltip: 'Exit distraction-free mode',
                    color: _paper.ink,
                    onPressed: () => setState(() => _distractionFree = false),
                    icon: const Icon(Icons.fullscreen_exit),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chapterFooter() {
    final hasPrev = _section > 0;
    final hasNext = _section + 1 < _epub.sections.length;
    if (!hasPrev && !hasNext) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.only(top: 16, bottom: 20),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: _paper.muted.withValues(alpha: 0.25)),
        ),
      ),
      child: Row(
        children: [
          if (hasPrev)
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: _paper.accent),
              onPressed: () => _jump(_section - 1),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Previous'),
            ),
          const Spacer(),
          if (hasNext)
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: _paper.accent),
              onPressed: () => _jump(_section + 1),
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.arrow_forward, size: 18),
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text(
                  'Next: ${_chapterTitleFor(_section + 1)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _selectionActionBar() {
    final selected = _selectedText;
    if (selected == null) return const SizedBox.shrink();
    return Container(
      color: _paper.chrome,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final option in _HighlightPalette.values)
              InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _createHighlight(selected, color: option.name),
                child: Tooltip(
                  message: 'Highlight ${option.label}',
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: option.swatch,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _paper.ink.withValues(alpha: 0.25),
                      ),
                    ),
                  ),
                ),
              ),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: _paper.accent),
              onPressed: () => _createHighlight(selected, openNoteEditor: true),
              icon: const Icon(Icons.note_add_outlined, size: 18),
              label: const Text('Add note'),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: _paper.ink),
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: selected)));
                setState(() => _selectedText = null);
                _showToast('Copied to clipboard');
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copy'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _epubBottomBar(int pct) => Container(
    color: _paper.chrome,
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Previous section',
              color: _paper.ink,
              disabledColor: _paper.muted.withValues(alpha: 0.4),
              onPressed: _section > 0 ? () => _jump(_section - 1) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _openReaderPanel(initialTab: 0),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          '$pct% · ${_section + 1} / ${_epub.sections.length}',
                          style: TextStyle(
                            color: _paper.ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (_bookmarks.isNotEmpty || _highlights.isNotEmpty)
                        Text(
                          [
                            if (_bookmarks.isNotEmpty)
                              '${_bookmarks.length} bookmark${_bookmarks.length == 1 ? '' : 's'}',
                            if (_highlights.isNotEmpty)
                              '${_highlights.length} note${_highlights.length == 1 ? '' : 's'}',
                          ].join(' · '),
                          style: TextStyle(color: _paper.muted, fontSize: 11),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Next section',
              color: _paper.ink,
              disabledColor: _paper.muted.withValues(alpha: 0.4),
              onPressed: _section + 1 < _epub.sections.length
                  ? () => _jump(_section + 1)
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _pdfView() => Column(
    children: [
      Expanded(
        child: PdfViewer.file(
          widget.book.file.path,
          controller: _pdf,
          initialPageNumber: _initialPage,
          params: PdfViewerParams(
            pageAnchor: PdfPageAnchor.topCenter,
            pageAnchorEnd: PdfPageAnchor.topCenter,
            onKey: (params, key, isRealKeyPress) {
              if (HardwareKeyboard.instance.isAltPressed &&
                  key == LogicalKeyboardKey.arrowLeft) {
                return false;
              }
              return null;
            },
            onViewSizeChanged: (size, previous, controller) {
              if (previous == null || !controller.isReady) return;
              final width = controller.layout.documentSize.width;
              final contentWidth = width * controller.currentZoom;
              final autoZoom = _pdfAutoZoom;
              if (autoZoom == null ||
                  (contentWidth - width * autoZoom).abs() > 1 ||
                  contentWidth <= size.width + 1 ||
                  contentWidth > previous.width + 1) {
                return;
              }
              unawaited(
                controller.goToPosition(
                  documentOffset: Offset(0, controller.visibleRect.top),
                  zoom: size.width / width,
                ),
              );
              _pdfAutoZoom = controller.currentZoom;
              _pdfResizeTop = controller.visibleRect.top;
            },
            onViewerReady: (document, controller) async {
              if (!mounted) return;
              _pdfAutoZoom = controller.currentZoom;
              setState(() => _totalPages = document.pages.length);
              try {
                final outline = await document.loadOutline();
                if (mounted) setState(() => _outline = outline);
              } on Exception {
                // A missing outline doesn't prevent reading the PDF.
              }
            },
            onPageChanged: _pdfPageChanged,
            errorBannerBuilder: (_, _, _, _) =>
                const Center(child: Text('This PDF could not be opened.')),
          ),
        ),
      ),
      _readerBar(
        label: _totalPages == 0 ? 'PDF' : '$_page / $_totalPages',
        previous: _totalPages > 0 && _page > 1
            ? () => _goToPdfPage(_page - 1)
            : null,
        next: _page < _totalPages ? () => _goToPdfPage(_page + 1) : null,
      ),
    ],
  );

  Widget _readerBar({
    required String label,
    VoidCallback? previous,
    VoidCallback? next,
    Color? ink,
  }) => SafeArea(
    top: false,
    child: Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Previous page',
            color: ink,
            onPressed: previous,
            icon: const Icon(Icons.chevron_left),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Semantics(
              liveRegion: true,
              child: Text(label, style: TextStyle(color: ink)),
            ),
          ),
          IconButton(
            tooltip: 'Next page',
            color: ink,
            onPressed: next,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    ),
  );
}

class _HighlightNoteSheet extends StatefulWidget {
  const _HighlightNoteSheet({
    required this.initial,
    required this.paper,
    required this.onDelete,
    required this.onSave,
  });

  final ReaderHighlight initial;
  final _Paper paper;
  final VoidCallback onDelete;
  final void Function(String color, String note) onSave;

  @override
  State<_HighlightNoteSheet> createState() => _HighlightNoteSheetState();
}

class _HighlightNoteSheetState extends State<_HighlightNoteSheet> {
  late final TextEditingController _controller;
  late String _color;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial.note);
    _color = widget.initial.color;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paper = widget.paper;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          0,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Highlight & note',
                    style: Theme.of(
                      context,
                    ).textTheme.titleLarge?.copyWith(color: paper.ink),
                  ),
                ),
                IconButton(
                  tooltip: 'Delete highlight',
                  color: paper.muted,
                  onPressed: widget.onDelete,
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: paper.page,
                borderRadius: BorderRadius.circular(10),
                border: Border(
                  left: BorderSide(
                    color: _HighlightPalette.byName(_color).swatch,
                    width: 4,
                  ),
                ),
              ),
              child: Text(
                widget.initial.text,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: paper.ink,
                  fontStyle: FontStyle.italic,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Text('Color', style: TextStyle(color: paper.muted)),
                const SizedBox(width: 12),
                for (final option in _HighlightPalette.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => setState(() => _color = option.name),
                      child: Semantics(
                        label: option.label,
                        selected: _color == option.name,
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: option.swatch,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _color == option.name
                                  ? paper.ink
                                  : Colors.transparent,
                              width: 2.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              maxLines: 4,
              minLines: 2,
              style: TextStyle(color: paper.ink),
              decoration: InputDecoration(
                labelText: 'Note',
                hintText: 'Add a thought or margin note…',
                labelStyle: TextStyle(color: paper.muted),
                hintStyle: TextStyle(color: paper.muted),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () =>
                      widget.onSave(_color, _controller.text.trim()),
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchSheet extends StatefulWidget {
  const _SearchSheet({
    required this.paper,
    required this.search,
    required this.chapterTitle,
    required this.onSelect,
  });

  final _Paper paper;
  final List<_SearchHit> Function(String query) search;
  final String Function(int section) chapterTitle;
  final ValueChanged<_SearchHit> onSelect;

  @override
  State<_SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<_SearchSheet> {
  final _controller = TextEditingController();
  var _query = '';
  var _results = <_SearchHit>[];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paper = widget.paper;
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: TextField(
              controller: _controller,
              autofocus: true,
              style: TextStyle(color: paper.ink),
              decoration: InputDecoration(
                labelText: 'Search in book',
                hintText: 'Word or phrase',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _controller.clear();
                          setState(() {
                            _query = '';
                            _results = [];
                          });
                        },
                        icon: const Icon(Icons.close),
                      ),
              ),
              onChanged: (value) {
                setState(() {
                  _query = value.trim();
                  _results = _query.length >= 2 ? widget.search(_query) : [];
                });
              },
            ),
          ),
          if (_query.length >= 2)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _results.isEmpty
                      ? 'No matches for “$_query”'
                      : '${_results.length}${_results.length == 100 ? '+' : ''} match${_results.length == 1 ? '' : 'es'}',
                  style: TextStyle(fontSize: 12, color: paper.muted),
                ),
              ),
            ),
          Expanded(
            child: ListView.separated(
              itemCount: _results.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final hit = _results[index];
                return ListTile(
                  title: Text(
                    widget.chapterTitle(hit.section),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text.rich(
                      TextSpan(
                        style: TextStyle(color: paper.muted),
                        children: [
                          TextSpan(text: hit.before),
                          TextSpan(
                            text: hit.match,
                            style: TextStyle(
                              color: paper.ink,
                              fontWeight: FontWeight.w700,
                              backgroundColor: _HighlightPalette
                                  .values
                                  .first
                                  .swatch
                                  .withValues(alpha: 0.35),
                            ),
                          ),
                          TextSpan(text: hit.after),
                        ],
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  onTap: () => widget.onSelect(hit),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _AutoScrollTocList extends StatefulWidget {
  const _AutoScrollTocList({
    required this.initialIndex,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int initialIndex;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_AutoScrollTocList> createState() => _AutoScrollTocListState();
}

class _AutoScrollTocListState extends State<_AutoScrollTocList> {
  final _controller = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.initialIndex > 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.hasClients) return;
        final target = ((widget.initialIndex - 2) * 52.0).clamp(
          0.0,
          _controller.position.maxScrollExtent,
        );
        _controller.jumpTo(target);
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _controller,
    padding: const EdgeInsets.symmetric(vertical: 8),
    itemCount: widget.itemCount,
    itemBuilder: widget.itemBuilder,
  );
}

class _Contents extends StatelessWidget {
  const _Contents({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Text(
            'Table of contents',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        ...children,
      ],
    ),
  );
}

typedef _Heading = ({String title, int section, int depth, String? anchor});
typedef _Section = ({String path, String markup, String plainText, int length});
typedef _SearchHit = ({
  int section,
  double fraction,
  String before,
  String match,
  String after,
});
typedef _EpubContents = ({
  List<_Section> sections,
  List<_Heading> headings,
  List<int> sectionStarts,
  int totalLength,
  Map<String, Uint8List> images,
});

const _htmlVoidTags = {
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

final _selfClosingTagPattern = RegExp(
  r'<([a-zA-Z][a-zA-Z0-9:-]*)(\s[^<>]*?)?/>',
);

/// Expands XHTML self-closing non-void tags (such as `<a id="ch1"/>`) so the
/// HTML5 parser does not leave them unclosed across the rest of the section.
String _expandSelfClosingXhtml(String markup) =>
    markup.replaceAllMapped(_selfClosingTagPattern, (match) {
      final tag = match.group(1)!;
      if (_htmlVoidTags.contains(tag.toLowerCase())) return match.group(0)!;
      final attrs = match.group(2) ?? '';
      return '<$tag$attrs></$tag>';
    });

const _blockBreakTags = {
  'br',
  'p',
  'div',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'li',
  'blockquote',
  'pre',
  'tr',
  'hr',
};

String _normalizeWhitespace(String input) =>
    input.replaceAll(RegExp(r'\s+'), ' ').trim();

String _extractPlainText(dom.Node root) {
  final buffer = StringBuffer();
  void walk(dom.Node node) {
    if (node is dom.Text) {
      buffer.write(node.data);
      return;
    }
    final isBreak =
        node is dom.Element &&
        _blockBreakTags.contains(node.localName?.toLowerCase());
    if (isBreak) buffer.write(' ');
    for (final child in node.nodes) {
      walk(child);
    }
    if (isBreak) buffer.write(' ');
  }

  walk(root);
  return _normalizeWhitespace(buffer.toString());
}

String _injectHighlights(String markup, List<ReaderHighlight> highlights) {
  if (highlights.isEmpty) return markup;
  final fragment = html.parseFragment(markup);
  final ordered = List.of(highlights)
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  for (final hl in ordered) {
    final needle = _normalizeWhitespace(hl.text);
    if (needle.isEmpty) continue;
    if (!_wrapHighlightInDom(
      fragment,
      needle,
      hl,
      breakTags: _blockBreakTags,
    )) {
      _wrapHighlightInDom(fragment, needle, hl, breakTags: const {'br'});
    }
  }
  return fragment.outerHtml;
}

bool _wrapHighlightInDom(
  dom.Node root,
  String needle,
  ReaderHighlight hl, {
  required Set<String> breakTags,
}) {
  final textNodes = <dom.Text>[];
  final nodeInMark = <bool>[];
  final spaceBefore = <bool>[];
  var pendingBreak = false;

  void collect(dom.Node node, bool insideMark) {
    final nextInsideMark =
        insideMark || (node is dom.Element && node.localName == 'mark');
    if (node is dom.Text) {
      textNodes.add(node);
      nodeInMark.add(nextInsideMark);
      spaceBefore.add(pendingBreak);
      pendingBreak = false;
      return;
    }
    final isBreak =
        node is dom.Element &&
        breakTags.contains(node.localName?.toLowerCase());
    if (isBreak) pendingBreak = true;
    for (final child in node.nodes) {
      collect(child, nextInsideMark);
    }
    if (isBreak) pendingBreak = true;
  }

  collect(root, false);
  if (textNodes.isEmpty) return false;

  final buffer = StringBuffer();
  final nodeForChar = <int>[];
  final offsetForChar = <int>[];
  var prevSpace = true;

  for (var n = 0; n < textNodes.length; n++) {
    if (spaceBefore[n] && !prevSpace) {
      prevSpace = true;
      buffer.write(' ');
      nodeForChar.add(-1);
      offsetForChar.add(-1);
    }
    final data = textNodes[n].data;
    for (var i = 0; i < data.length; i++) {
      final ch = data[i];
      final isSpace = ch.trim().isEmpty;
      if (isSpace) {
        if (prevSpace) continue;
        prevSpace = true;
        buffer.write(' ');
        nodeForChar.add(n);
        offsetForChar.add(i);
      } else {
        prevSpace = false;
        buffer.write(ch);
        nodeForChar.add(n);
        offsetForChar.add(i);
      }
    }
  }

  final flat = buffer.toString();
  var matchStart = -1;
  var searchFrom = 0;
  for (var occ = 0; occ <= hl.occurrence; occ++) {
    final idx = flat.indexOf(needle, searchFrom);
    if (idx < 0) break;
    matchStart = idx;
    searchFrom = idx + needle.length;
  }
  if (matchStart < 0) return false;

  final matchEnd = matchStart + needle.length - 1;
  final firstNodeIdx = nodeForChar[matchStart];
  final lastNodeIdx = nodeForChar[matchEnd];

  for (var n = lastNodeIdx; n >= firstNodeIdx; n--) {
    if (nodeInMark[n]) continue;
    final textNode = textNodes[n];
    final parent = textNode.parentNode;
    if (parent == null) continue;
    final data = textNode.data;
    final start = n == firstNodeIdx ? offsetForChar[matchStart] : 0;
    final end = n == lastNodeIdx ? offsetForChar[matchEnd] + 1 : data.length;
    if (start >= end || start < 0 || end > data.length) continue;

    final before = data.substring(0, start);
    final middle = data.substring(start, end);
    final after = data.substring(end);

    final replacement = <dom.Node>[];
    if (before.isNotEmpty) replacement.add(dom.Text(before));
    final mark = dom.Element.tag('mark')
      ..attributes['data-hl'] = hl.id
      ..attributes['data-color'] = hl.color
      ..attributes['data-has-note'] = hl.note.isNotEmpty ? '1' : '0'
      ..append(dom.Text(middle));
    if (n == firstNodeIdx) {
      final anchor = dom.Element.tag('span')
        ..attributes['id'] = 'hl-${hl.id}'
        ..append(mark);
      replacement.add(anchor);
    } else {
      replacement.add(mark);
    }
    if (after.isNotEmpty) replacement.add(dom.Text(after));

    final insertIndex = parent.nodes.indexOf(textNode);
    if (insertIndex < 0) continue;
    textNode.remove();
    for (var k = 0; k < replacement.length; k++) {
      parent.nodes.insert(insertIndex + k, replacement[k]);
    }
  }
  return true;
}

String? _assetPath(String base, String? link) {
  if (link == null || link.isEmpty) return null;
  final url = Uri.tryParse(link);
  if (url == null ||
      url.hasScheme ||
      url.hasAuthority ||
      url.path.startsWith('/')) {
    return null;
  }
  final resolved = Uri(path: '/$base').resolveUri(url).path;
  return _epubPath(resolved.substring(1));
}

String _epubPath(String href) =>
    paths.posix.normalize(Uri.decodeComponent(href).replaceAll(r'\', '/'));

Future<_EpubContents> _parseEpub(Uint8List bytes) async {
  final book = await EpubReader.openBook(bytes);
  final content = book.content!;
  final files = {
    for (final entry in content.html.entries) _epubPath(entry.key): entry.value,
  };
  final package = book.schema?.package;
  final manifestItems = package?.manifest?.items ?? <EpubManifestItem>[];
  final hrefs = {for (final item in manifestItems) item.id: item.href};
  final spinePaths = <String>{
    for (final item in package?.spine?.items ?? <EpubSpineItemRef>[])
      if (hrefs[item.idRef] case final href?) _epubPath(href),
  };
  if (spinePaths.isEmpty) spinePaths.addAll(files.keys);

  final sections = <_Section>[];
  final sectionStarts = <int>[];
  var totalLength = 0;

  for (final path in spinePaths) {
    final file = files[path];
    if (file == null) continue;
    final raw = await file.readContentAsText();
    final doc = html.parse(_expandSelfClosingXhtml(raw));
    final body = doc.body;
    if (body == null) continue;
    for (final svg in body.querySelectorAll('svg')) {
      final images = svg.querySelectorAll('image');
      if (images.length != 1) continue;
      final image = images.single;
      final source =
          image.attributes['href'] ??
          image.attributes.entries
              .where((attr) => attr.key.toString().endsWith('href'))
              .firstOrNull
              ?.value;
      if (source == null) continue;
      svg.replaceWith(dom.Element.tag('img')..attributes['src'] = source);
    }
    for (final node in body.querySelectorAll(
      'script, style, link, iframe, object, embed, audio, video, source, form',
    )) {
      node.remove();
    }
    for (final anchor in body.querySelectorAll('a')) {
      final href = anchor.attributes['href']?.trim() ?? '';
      if (href.isNotEmpty) continue;
      final span = dom.Element.tag('span');
      if (anchor.attributes['id'] case final id? when id.isNotEmpty) {
        span.attributes['id'] = id;
      }
      for (final child in List<dom.Node>.from(anchor.nodes)) {
        span.append(child);
      }
      anchor.replaceWith(span);
    }
    for (final node in body.querySelectorAll('[style]')) {
      node.attributes.remove('style');
    }
    final plainText = _extractPlainText(body);
    final length = math.max(plainText.length, 1);
    sectionStarts.add(totalLength);
    totalLength += length;
    sections.add((
      path: path,
      markup: body.innerHtml,
      plainText: plainText,
      length: length,
    ));
  }
  if (sections.isEmpty) {
    throw const FormatException('EPUB without readable sections.');
  }

  final headings = <_Heading>[];
  final tocId = package?.spine?.tableOfContents;
  final tocBasePath = tocId != null && hrefs[tocId] != null
      ? _epubPath(hrefs[tocId]!)
      : '';

  void addNcxHeadings(List<EpubNavigationPoint> items, int depth) {
    for (final item in items) {
      if (item.content?.source case final source?) {
        final parts = source.split('#');
        final resolved = tocBasePath.isNotEmpty
            ? _assetPath(tocBasePath, parts.first)
            : null;
        final direct = _epubPath(parts.first);
        var section = resolved != null
            ? sections.indexWhere((entry) => entry.path == resolved)
            : -1;
        if (section < 0) {
          section = sections.indexWhere((entry) => entry.path == direct);
        }
        if (section >= 0) {
          headings.add((
            title:
                item.navigationLabels.firstOrNull?.text?.trim() ??
                'Section ${section + 1}',
            section: section,
            depth: depth,
            anchor: parts.length > 1 ? Uri.decodeComponent(parts.last) : null,
          ));
        }
      }
      addNcxHeadings(item.childNavigationPoints, depth + 1);
    }
  }

  addNcxHeadings(book.schema?.navigation?.navMap?.points ?? [], 0);

  // EPUB 3 nav.xhtml fallback when no NCX navMap is present.
  if (headings.isEmpty) {
    final navItem = manifestItems.where((item) {
      final props = item.properties?.split(RegExp(r'\s+')) ?? const <String>[];
      return props.contains('nav');
    }).firstOrNull;
    if (navItem?.href case final navHref?) {
      final navPath = _epubPath(navHref);
      final navFile = files[navPath];
      if (navFile != null) {
        final navDoc = html.parse(
          _expandSelfClosingXhtml(await navFile.readContentAsText()),
        );
        final navElement =
            navDoc
                .querySelectorAll('nav')
                .where(
                  (el) =>
                      (el.attributes['epub:type'] ?? '').contains('toc') ||
                      (el.attributes['type'] ?? '').contains('toc'),
                )
                .firstOrNull ??
            navDoc.querySelector('nav');
        void walkList(dom.Element? list, int depth) {
          if (list == null) return;
          for (final li in list.children.where((c) => c.localName == 'li')) {
            final link = li.children
                .where((c) => c.localName == 'a')
                .firstOrNull;
            if (link != null) {
              final href = link.attributes['href'];
              if (href != null && href.isNotEmpty) {
                final parts = href.split('#');
                final resolved =
                    _assetPath(navPath, parts.first) ?? _epubPath(parts.first);
                final section = sections.indexWhere(
                  (entry) => entry.path == resolved,
                );
                if (section >= 0) {
                  final label = _normalizeWhitespace(link.text);
                  headings.add((
                    title: label.isEmpty ? 'Section ${section + 1}' : label,
                    section: section,
                    depth: depth,
                    anchor: parts.length > 1
                        ? Uri.decodeComponent(parts.last)
                        : null,
                  ));
                }
              }
            }
            for (final nested in li.children.where(
              (c) => c.localName == 'ol' || c.localName == 'ul',
            )) {
              walkList(nested, depth + 1);
            }
          }
        }

        if (navElement != null) {
          walkList(navElement.querySelector('ol, ul'), 0);
        }
      }
    }
  }

  if (headings.isEmpty) {
    for (var i = 0; i < sections.length; i++) {
      headings.add((
        title: 'Section ${i + 1}',
        section: i,
        depth: 0,
        anchor: null,
      ));
    }
  }
  return (
    sections: sections,
    headings: headings,
    sectionStarts: sectionStarts,
    totalLength: totalLength,
    images: {
      for (final file in content.images.entries)
        _epubPath(file.key): Uint8List.fromList(
          await file.value.readContentAsBytes(),
        ),
    },
  );
}
