import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/opds.dart';

void main() {
  test(
    'Calibre-Web entries expose books, navigation, metadata and next page',
    () {
      final feed = CatalogFeed.parse('''
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Olson EBooks</title><link rel="next" href="?offset=12"/>
        <entry><id>/base/opds/author</id><title>Authors</title>
          <link href="/base/opds/author" type="application/atom+xml;profile=opds-catalog"/>
        </entry>
        <entry><id>urn:uuid:id</id><title>A &amp; B</title>
          <author><name>Jane Austen</name></author><category term="Fiction"/>
          <updated>2020-01-01T00:00:00Z</updated>
          <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">SERIES: Test<br/><p>A book.</p></div></content>
          <link rel="http://opds-spec.org/image" href="/base/opds/cover/7"/>
          <link rel="http://opds-spec.org/acquisition" title="epub" type="application/epub+zip" href="download/7/epub/"/>
        </entry>
      </feed>
    ''', Uri.parse('http://example.test/base/opds/new'));

      expect(feed.title, 'Olson EBooks');
      expect(
        feed.next!.toString(),
        'http://example.test/base/opds/new?offset=12',
      );
      expect(feed.entries.first.subsection!.path, '/base/opds/author');
      final book = feed.entries.last;
      expect(book.title, 'A & B');
      expect(book.authors, ['Jane Austen']);
      expect(book.tags, ['Fiction']);
      expect(book.updated?.year, 2020);
      expect(book.description, 'SERIES: Test\nA book.');
      expect(book.cover!.path, '/base/opds/cover/7');
      expect(book.formats.single.name, 'EPUB');
      expect(book.formats.single.url.path, '/base/opds/download/7/epub/');
    },
  );

  test('rejects a login page posing as an OPDS feed', () {
    expect(
      () => CatalogFeed.parse('<html/>', Uri.parse('https://example.test')),
      throwsFormatException,
    );
  });
}
