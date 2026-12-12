import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/reader.dart';
import 'package:olson_ebooks/storage.dart';

void main() {
  testWidgets(
    'keeps saved progress across extent changes until user scrolling',
    (tester) async {
      await openBook(tester, body: filler(60), progress: {'offset': 0.6});
      final view = find.byType(SingleChildScrollView).first;
      final scroll = tester.widget<SingleChildScrollView>(view).controller!;
      double savedOffset() => 0.6 * scroll.position.maxScrollExtent;

      expect(scroll.offset, closeTo(savedOffset(), 1));
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(savedOffset(), 1));

      await tester.drag(view, const Offset(0, -100));
      await tester.pumpAndSettle();
      final userOffset = scroll.offset;
      expect(userOffset, greaterThan(savedOffset()));
      await tester.binding.setSurfaceSize(const Size(800, 500));
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(userOffset, 1));
    },
  );

  testWidgets('resolves escaped image filenames', (tester) async {
    await openBook(
      tester,
      body: '<img src="../images/Title%20Page.png" />',
      extras: {'images/Title Page.png': imagePng},
      manifest:
          '<item id="image" href="images/Title%20Page.png" media-type="image/png"/>',
    );
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('TOC scrolls to a heading within its section', (tester) async {
    await openBook(
      tester,
      body: '${filler(20)}<h2 id="heading">Target</h2>${filler(20)}',
    );
    final target = find.text('Target');
    expect(tester.getTopLeft(target).dy, greaterThan(600));
    await tester.tap(find.byTooltip('Table of contents'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Named heading'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(target).dy, inInclusiveRange(50, 150));
  });

  testWidgets('opens an EPUB with escaped manifest and TOC chapter paths', (
    tester,
  ) async {
    await openBook(tester, chapter: 'text/Chapter%201.xhtml');
    expect(find.text('Opening paragraph'), findsOneWidget);
    await tester.tap(find.byTooltip('Table of contents'));
    await tester.pumpAndSettle();
    expect(find.text('Named heading'), findsOneWidget);
  });
}

final imagePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWnQAAAAASUVORK5CYII=',
);

String filler(int count) => List.filled(count, '<p>Paragraph</p>').join();

Future<void> openBook(
  WidgetTester tester, {
  String chapter = 'text/chapter.xhtml',
  String? body,
  Map<String, List<int>> extras = const {},
  String manifest = '',
  Map<String, Object>? progress,
}) async {
  final folder = Directory.systemTemp.createTempSync('olson-reader-test-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final book = LocalBook(folder, 'Test', '', 'EPUB', 'application/epub+zip');
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
  final html = body ?? '<p>Opening paragraph</p><h2 id="heading">Target</h2>';
  final files = {
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml':
        '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
      <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
    'book.opf':
        '''<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Test</dc:title><dc:identifier id="id">test</dc:identifier></metadata>
      <manifest><item id="chapter" href="$chapter" media-type="application/xhtml+xml"/>
      <item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>$manifest</manifest>
      <spine toc="toc"><itemref idref="chapter"/></spine></package>''',
    'toc.ncx':
        '''<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/>
      <docTitle><text>Test</text></docTitle><navMap><navPoint id="one" playOrder="1">
      <navLabel><text>Named heading</text></navLabel><content src="$chapter#heading"/>
      </navPoint></navMap></ncx>''',
    Uri.decodeComponent(chapter):
        '<html xmlns="http://www.w3.org/1999/xhtml"><body>$html</body></html>',
  };
  for (final entry in files.entries) {
    add(entry.key, utf8.encode(entry.value));
  }
  extras.forEach(add);
  book.file.writeAsBytesSync(ZipEncoder().encode(archive));
  if (progress != null) {
    await tester.runAsync(() => book.writeProgress(progress));
  }
  await tester.pumpWidget(MaterialApp(home: BookReader(book: book)));
  for (
    var i = 0;
    i < 100 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}
