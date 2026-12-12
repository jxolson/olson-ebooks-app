import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

class BookFormat {
  const BookFormat(this.name, this.mime, this.url);

  final String name;
  final String mime;
  final Uri url;

  bool get readable => name == 'EPUB' || name == 'PDF';
  bool get sendable => ['EPUB', 'PDF', 'AZW'].contains(name);
}

class CatalogEntry {
  const CatalogEntry({
    required this.id,
    required this.title,
    this.authors = const [],
    this.tags = const [],
    this.formats = const [],
    this.description = '',
    this.updated,
    this.cover,
    this.subsection,
  });

  final String id;
  final String title;
  final List<String> authors;
  final List<String> tags;
  final List<BookFormat> formats;
  final String description;
  final DateTime? updated;
  final Uri? cover;
  final Uri? subsection;
}

class CatalogFeed {
  const CatalogFeed(this.title, this.entries, this.next);

  final String title;
  final List<CatalogEntry> entries;
  final Uri? next;

  factory CatalogFeed.parse(String body, Uri url) {
    final XmlElement root;
    try {
      root = XmlDocument.parse(body).rootElement;
    } on XmlException {
      throw const FormatException('Not an OPDS feed.');
    }
    if (root.localName != 'feed') {
      throw const FormatException('Not an OPDS feed.');
    }
    Uri? resolve(XmlElement link) {
      final href = link.getAttribute('href');
      return href == null || href.isEmpty ? null : url.resolve(href);
    }

    final entries = <CatalogEntry>[];
    for (final node in root.findElements('entry')) {
      final formats = <BookFormat>[];
      Uri? cover;
      Uri? thumbnail;
      Uri? subsection;
      for (final link in node.findElements('link')) {
        final href = resolve(link);
        if (href == null) continue;
        final rel = link.getAttribute('rel') ?? '';
        final mime = link.getAttribute('type') ?? '';
        if (rel.startsWith('http://opds-spec.org/acquisition')) {
          final suffix = href.pathSegments.where((part) => part.isNotEmpty);
          final title = link.getAttribute('title')?.trim();
          final name = title != null && title.isNotEmpty
              ? title
              : switch (mime) {
                  'application/epub+zip' => 'EPUB',
                  'application/pdf' => 'PDF',
                  _ => suffix.isEmpty ? 'FILE' : suffix.last.split('.').last,
                };
          formats.add(BookFormat(name.toUpperCase(), mime, href));
        } else if (rel == 'http://opds-spec.org/image') {
          cover = href;
        } else if (rel == 'http://opds-spec.org/image/thumbnail') {
          thumbnail = href;
        } else if (rel == 'subsection' ||
            (rel.isEmpty && mime.startsWith('application/atom+xml'))) {
          subsection = href;
        }
      }
      final title = _value(node, 'title');
      final content = node.getElement('content') ?? node.getElement('summary');
      final raw = content?.getAttribute('type') == 'xhtml'
          ? content!.children
                .map(
                  (node) => node is XmlElement
                      ? node.toXmlString()
                      : node.value ?? '',
                )
                .join()
          : content?.innerText ?? '';
      final description = content?.getAttribute('type') == 'text'
          ? raw
          : (html
                    .parseFragment(
                      raw.replaceAll(
                        RegExp(r'<br\s*/?>', caseSensitive: false),
                        '\n',
                      ),
                    )
                    .text ??
                raw);
      final id = _value(node, 'id');
      entries.add(
        CatalogEntry(
          id: id.isEmpty
              ? (formats.firstOrNull?.url ?? subsection)?.toString() ?? title
              : id,
          title: title.isEmpty ? 'Untitled' : title,
          authors: node
              .findElements('author')
              .map((author) => _value(author, 'name'))
              .where((name) => name.isNotEmpty)
              .toList(),
          tags: node
              .findElements('category')
              .map(
                (tag) =>
                    tag.getAttribute('label') ?? tag.getAttribute('term') ?? '',
              )
              .where((tag) => tag.isNotEmpty)
              .toList(),
          description: description.trim(),
          updated: DateTime.tryParse(_value(node, 'updated')),
          formats: formats,
          cover: cover ?? thumbnail,
          subsection: subsection,
        ),
      );
    }
    final next = root
        .findElements('link')
        .where((link) => link.getAttribute('rel') == 'next')
        .firstOrNull;
    return CatalogFeed(
      _value(root, 'title'),
      entries,
      next == null ? null : resolve(next),
    );
  }
}

String _value(XmlElement node, String name) =>
    node.getElement(name)?.innerText.trim() ?? '';
