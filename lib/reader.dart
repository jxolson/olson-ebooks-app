import 'dart:async';
import 'package:epub_plus/epub_plus.dart' hide Image;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
  light('Light', Color(0xfffaf9f5), Color(0xff29241e)),
  sepia('Sepia', Color(0xfff3e6c9), Color(0xff372b1c)),
  dark('Dark', Color(0xff21201f), Color(0xffece4d7));

  const _Paper(this.label, this.page, this.ink);
  final String label;
  final Color page;
  final Color ink;
}

class _BookReaderState extends State<BookReader> {
  final _scroll = ScrollController();
  final _pdf = PdfViewerController();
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
  var _paper = _Paper.light;
  var _fraction = 0.0;
  var _restoring = false;
  var _resuming = true;
  Timer? _pending;
  Future<void> _writes = Future.value();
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
      _epub = await compute(_parseEpub, await widget.book.file.readAsBytes());
      _section = ((progress['section'] as int?) ?? 0).clamp(
        0,
        _epub.sections.length - 1,
      );
      _fraction = ((progress['offset'] as num?)?.toDouble() ?? 0).clamp(0, 1);
      _font = ((progress['font'] as num?)?.toDouble() ?? 20).clamp(14, 34);
      _paper =
          _Paper.values
              .where((paper) => paper.name == progress['paper'])
              .firstOrNull ??
          _Paper.light;
    } else {
      _initialPage = _page = (progress['page'] as int?) ?? 1;
    }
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

  void _scrolled() {
    if (_restoring || !_scroll.hasClients) return;
    _resuming = false;
    final max = _scroll.position.maxScrollExtent;
    _fraction = max > 0 ? (_scroll.offset / max).clamp(0, 1) : 0;
    _queueSave();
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
            'paper': _paper.name,
            'font': _font,
          }
        : <String, Object>{'page': _page};
    _writes = _writes
        .then((_) => widget.book.writeProgress(state))
        .catchError((Object _) {});
  }

  @override
  void dispose() {
    _pdf.removeListener(_pdfMoved);
    if (_pending?.isActive ?? false) {
      _pending!.cancel();
      _save();
    }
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

  void _jump(int section, [String? anchor]) {
    _resuming = false;
    setState(() {
      _section = section;
      _htmlKey = GlobalKey();
      _fraction = 0;
    });
    _restoreScroll();
    if (anchor != null && anchor.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final key = AnchorKey.forId(_htmlKey, anchor);
        if (key?.currentContext case final anchorContext?) {
          Scrollable.ensureVisible(anchorContext);
        }
      });
    }
    _queueSave();
  }

  void _epubContents() async {
    final chosen = await showModalBottomSheet<_Heading>(
      context: context,
      showDragHandle: true,
      builder: (context) => _Contents(
        children: [
          for (final heading in _epub.headings)
            ListTile(
              contentPadding: EdgeInsets.only(
                left: 24 + heading.depth * 14.0,
                right: 20,
              ),
              selected: heading.section == _section,
              title: Text(heading.title),
              onTap: () => Navigator.pop(context, heading),
            ),
        ],
      ),
    );
    if (mounted && chosen != null) _jump(chosen.section, chosen.anchor);
  }

  void _readerOptions() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Reading appearance',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final paper in _Paper.values)
                      ChoiceChip(
                        label: Text(paper.label),
                        selected: _paper == paper,
                        onSelected: (_) {
                          setState(() => _paper = paper);
                          refresh(() {});
                          _queueSave();
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('Text size · ${_font.round()}'),
                Slider(
                  value: _font,
                  min: 14,
                  max: 34,
                  divisions: 10,
                  onChanged: (value) {
                    setState(() => _font = value);
                    refresh(() {});
                    _restoreScroll();
                    _queueSave();
                  },
                ),
              ],
            ),
          ),
        ),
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

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _loading,
    builder: (context, snapshot) {
      final ready =
          snapshot.connectionState == ConnectionState.done &&
          !snapshot.hasError;
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.book.title),
          actions: [
            if (ready && (_isEpub || _outline.isNotEmpty))
              IconButton(
                tooltip: 'Table of contents',
                icon: const Icon(Icons.toc),
                onPressed: _isEpub ? _epubContents : _pdfContents,
              ),
            if (ready && _isEpub)
              IconButton(
                tooltip: 'Reading appearance',
                icon: const Icon(Icons.text_fields),
                onPressed: _readerOptions,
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
      );
    },
  );

  Widget _epubView() {
    final item = _epub.sections[_section];
    return ColoredBox(
      color: _paper.page,
      child: Column(
        children: [
          Expanded(
            child: NotificationListener<ScrollMetricsNotification>(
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 26,
                    vertical: 24,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 700),
                      child: Html(
                        key: ObjectKey(_htmlKey),
                        anchorKey: _htmlKey,
                        data: item.markup,
                        style: {
                          'body': Style(
                            color: _paper.ink,
                            fontSize: FontSize(_font),
                            fontFamily: 'serif',
                            lineHeight: const LineHeight(1.55),
                          ),
                          'a': Style(
                            color: _paper.ink,
                            textDecoration: TextDecoration.underline,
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
                                  : Image.memory(
                                      bytes,
                                      errorBuilder: (_, _, _) =>
                                          const SizedBox.shrink(),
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
                          if (index >= 0) _jump(index, link?.fragment);
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _readerBar(
            label: '${_section + 1} / ${_epub.sections.length}',
            previous: _section > 0 ? () => _jump(_section - 1) : null,
            next: _section + 1 < _epub.sections.length
                ? () => _jump(_section + 1)
                : null,
            ink: _paper.ink,
          ),
        ],
      ),
    );
  }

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
            tooltip: 'Previous section',
            color: ink,
            onPressed: previous,
            icon: const Icon(Icons.chevron_left),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(label, style: TextStyle(color: ink)),
          ),
          IconButton(
            tooltip: 'Next section',
            color: ink,
            onPressed: next,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    ),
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
typedef _Section = ({String path, String markup});
typedef _EpubContents = ({
  List<_Section> sections,
  List<_Heading> headings,
  Map<String, Uint8List> images,
});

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
  final hrefs = {
    for (final item in package?.manifest?.items ?? <EpubManifestItem>[])
      item.id: item.href,
  };
  final paths = <String>{
    for (final item in package?.spine?.items ?? <EpubSpineItemRef>[])
      if (hrefs[item.idRef] case final href?) _epubPath(href),
  };
  if (paths.isEmpty) paths.addAll(files.keys);
  final sections = <_Section>[];
  for (final path in paths) {
    final file = files[path];
    if (file == null) continue;
    final doc = html.parse(await file.readContentAsText());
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
    for (final node in body.querySelectorAll('[style]')) {
      node.attributes.remove('style');
    }
    sections.add((path: path, markup: body.innerHtml));
  }
  if (sections.isEmpty) {
    throw const FormatException('EPUB without readable sections.');
  }
  final headings = <_Heading>[];
  void addHeadings(List<EpubNavigationPoint> items, int depth) {
    for (final item in items) {
      if (item.content?.source case final source?) {
        final parts = source.split('#');
        final path = _epubPath(parts.first);
        final section = sections.indexWhere((entry) => entry.path == path);
        if (section >= 0) {
          headings.add((
            title:
                item.navigationLabels.firstOrNull?.text ??
                'Section ${section + 1}',
            section: section,
            depth: depth,
            anchor: parts.length > 1 ? Uri.decodeComponent(parts.last) : null,
          ));
        }
      }
      addHeadings(item.childNavigationPoints, depth + 1);
    }
  }

  addHeadings(book.schema?.navigation?.navMap?.points ?? [], 0);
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
    images: {
      for (final file in content.images.entries)
        _epubPath(file.key): Uint8List.fromList(
          await file.value.readContentAsBytes(),
        ),
    },
  );
}
