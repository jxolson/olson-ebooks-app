import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_html/flutter_html.dart';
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

  testWidgets('does not turn XHTML self-closing anchor tags into links', (
    tester,
  ) async {
    await openBook(
      tester,
      body: '<h2><a id="chap01"/>Chapter One</h2><p>Clean prose paragraph.</p>',
    );
    final htmlWidget = tester.widget<Html>(find.byType(Html));
    expect(htmlWidget.data, isNot(contains('<a ')));
    expect(htmlWidget.data, contains('id="chap01"'));
    expect(find.text('Clean prose paragraph.'), findsOneWidget);
  });

  testWidgets('applies readable ink colors in Dark and Black themes', (
    tester,
  ) async {
    final book = await openBook(
      tester,
      body: '<p>Night reading prose.</p>',
      progress: {'paper': 'dark', 'font': 22, 'fontFamily': 'sans'},
    );
    final htmlWidget = tester.widget<Html>(find.byType(Html));
    expect(htmlWidget.style['body']?.color, const Color(0xffece4d7));
    expect(htmlWidget.style['body']?.fontFamily, 'sans-serif');
    expect(htmlWidget.style['p']?.color, const Color(0xffece4d7));

    await tester.tap(find.byTooltip('Reading appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Black'));
    await tester.pumpAndSettle();
    final updatedHtml = tester.widget<Html>(find.byType(Html));
    expect(updatedHtml.style['body']?.color, const Color(0xffdcd6cb));

    await tester.pump(const Duration(milliseconds: 400));
    await _flushIo(tester);
    final saved = await tester.runAsync(book.readProgress);
    expect(saved?['paper'], 'black');
    expect(saved?['fontFamily'], 'sans');
  });

  testWidgets('toggles and persists bookmarks and lists them in the panel', (
    tester,
  ) async {
    final book = await openBook(
      tester,
      body: '<p>Memorable opening sentence for bookmarking.</p>',
    );
    await tester.tap(find.byTooltip('Add bookmark'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove bookmark'), findsOneWidget);

    await tester.tap(find.byTooltip('Table of contents'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bookmarks (1)'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ListTile),
        matching: find.textContaining('Memorable opening sentence'),
      ),
      findsOneWidget,
    );

    ReaderAnnotations? annotations;
    for (var i = 0; i < 100; i++) {
      annotations = await tester.runAsync(book.readAnnotations);
      if (annotations != null && annotations.bookmarks.isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(annotations?.bookmarks, hasLength(1));
  });

  testWidgets('renders saved highlights with notes and opens note editor', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 6, 15);
    await openBook(
      tester,
      body: '<p>It is a truth universally acknowledged in every village.</p>',
      annotations: ReaderAnnotations(
        highlights: [
          ReaderHighlight(
            id: 'hl-1',
            section: 0,
            text: 'universally acknowledged',
            color: 'yellow',
            note: 'Famous opening line',
            chapterTitle: 'Named heading',
            fraction: 0,
            createdAt: now,
            updatedAt: now,
          ),
        ],
      ),
    );
    final htmlWidget = tester.widget<Html>(find.byType(Html));
    expect(htmlWidget.data, contains('<mark'));
    expect(htmlWidget.data, contains('data-hl="hl-1"'));
    expect(htmlWidget.data, contains('data-has-note="1"'));

    await tester.tap(find.byTooltip('Table of contents'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Notes (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Famous opening line'), findsOneWidget);
  });

  testWidgets('searches across sections and offers a return-to-spot chip', (
    tester,
  ) async {
    await openMultiSectionBook(tester);
    await tester.tap(find.byTooltip('Search in book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Jabberwocky');
    await tester.pumpAndSettle();
    expect(find.text('1 match'), findsOneWidget);
    await tester.tap(find.text('Chapter Two'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Jabberwocky'), findsOneWidget);
    expect(find.text('Back to Chapter One'), findsOneWidget);
  });

  testWidgets('falls back to EPUB 3 nav.xhtml when NCX is absent', (
    tester,
  ) async {
    await openEpub3NavBook(tester);
    await tester.tap(find.byTooltip('Table of contents'));
    await tester.pumpAndSettle();
    expect(find.text('Prologue'), findsOneWidget);
    expect(find.text('Epilogue'), findsOneWidget);
  });

  testWidgets(
    'collapses secondary reader actions into overflow menu on narrow split-view widths',
    (tester) async {
      await openBook(tester);
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Table of contents'), findsOneWidget);
      expect(find.byTooltip('Reading appearance'), findsOneWidget);
      expect(find.byTooltip('Search in book'), findsNothing);
      expect(find.byTooltip('More reader actions'), findsOneWidget);

      await tester.tap(find.byTooltip('More reader actions'));
      await tester.pumpAndSettle();
      expect(find.text('Search in book'), findsOneWidget);
      expect(find.text('Add bookmark'), findsOneWidget);
      expect(find.text('Distraction-free mode'), findsOneWidget);
      await tester.tap(find.text('Search in book'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      Navigator.of(tester.element(find.byType(TextField))).pop();
      await tester.pumpAndSettle();

      await tester.binding.setSurfaceSize(const Size(820, 1020));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Search in book'), findsOneWidget);
      expect(find.byTooltip('More reader actions'), findsNothing);
    },
  );

  testWidgets(
    'supports keyboard shortcuts for font size, TOC, and appearance',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await openBook(tester);

      double bodyFontSize() =>
          tester.widget<Html>(find.byType(Html)).style['body']!.fontSize!.value;

      final initial = bodyFontSize();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(bodyFontSize(), initial + 2);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(bodyFontSize(), initial);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.pumpAndSettle();
      expect(find.text('Named heading'), findsOneWidget);
      Navigator.of(tester.element(find.text('Named heading'))).pop();
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pumpAndSettle();
      expect(find.text('Black'), findsOneWidget);
    },
  );
}

final imagePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWnQAAAAASUVORK5CYII=',
);

String filler(int count) => List.filled(count, '<p>Paragraph</p>').join();

Future<LocalBook> openBook(
  WidgetTester tester, {
  String chapter = 'text/chapter.xhtml',
  String? body,
  Map<String, List<int>> extras = const {},
  String manifest = '',
  Map<String, Object>? progress,
  ReaderAnnotations? annotations,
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
  if (annotations != null) {
    await tester.runAsync(() => book.writeAnnotations(annotations));
  }
  await _pumpReader(tester, book);
  return book;
}

Future<void> openMultiSectionBook(WidgetTester tester) async {
  final folder = Directory.systemTemp.createTempSync('olson-reader-multi-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final book = LocalBook(folder, 'Multi', '', 'EPUB', 'application/epub+zip');
  final archive = Archive();
  void add(String name, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
      <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
  );
  add(
    'book.opf',
    '''<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Multi</dc:title><dc:identifier id="id">multi</dc:identifier></metadata>
      <manifest>
        <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
        <item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
      </manifest>
      <spine toc="toc"><itemref idref="c1"/><itemref idref="c2"/></spine></package>''',
  );
  add(
    'toc.ncx',
    '''<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/>
      <docTitle><text>Multi</text></docTitle><navMap>
        <navPoint id="n1" playOrder="1"><navLabel><text>Chapter One</text></navLabel><content src="ch1.xhtml"/></navPoint>
        <navPoint id="n2" playOrder="2"><navLabel><text>Chapter Two</text></navLabel><content src="ch2.xhtml"/></navPoint>
      </navMap></ncx>''',
  );
  add('ch1.xhtml', '<html><body><p>First chapter content.</p></body></html>');
  add(
    'ch2.xhtml',
    '<html><body><p>Beware the Jabberwocky, my son.</p></body></html>',
  );
  book.file.writeAsBytesSync(ZipEncoder().encode(archive));
  await _pumpReader(tester, book);
}

Future<void> openEpub3NavBook(WidgetTester tester) async {
  final folder = Directory.systemTemp.createTempSync('olson-reader-epub3-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final book = LocalBook(folder, 'EPUB3', '', 'EPUB', 'application/epub+zip');
  final archive = Archive();
  void add(String name, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
      <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
  );
  add(
    'OEBPS/content.opf',
    '''<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>EPUB3</dc:title><dc:identifier id="id">e3</dc:identifier></metadata>
      <manifest>
        <item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
        <item id="p1" href="text/p1.xhtml" media-type="application/xhtml+xml"/>
        <item id="p2" href="text/p2.xhtml" media-type="application/xhtml+xml"/>
      </manifest>
      <spine><itemref idref="p1"/><itemref idref="p2"/></spine></package>''',
  );
  add(
    'OEBPS/nav.xhtml',
    '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
      <head><title>Contents</title></head>
      <body><nav epub:type="toc"><ol>
        <li><a href="text/p1.xhtml">Prologue</a></li>
        <li><a href="text/p2.xhtml">Epilogue</a></li>
      </ol></nav></body></html>''',
  );
  add('OEBPS/text/p1.xhtml', '<html><body><p>Opening scene.</p></body></html>');
  add('OEBPS/text/p2.xhtml', '<html><body><p>Closing scene.</p></body></html>');
  book.file.writeAsBytesSync(ZipEncoder().encode(archive));
  await _pumpReader(tester, book);
}

Future<void> _flushIo(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

Future<void> _pumpReader(WidgetTester tester, LocalBook book) async {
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
