import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/calibre.dart';
import 'package:olson_ebooks/opds.dart';
import 'package:olson_ebooks/storage.dart';
import 'package:path/path.dart' as paths;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    final support = await Directory.systemTemp.createTemp(
      'olson-offline-test-',
    );
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => support.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await support.delete(recursive: true);
    });
  });

  test('keeps JSON downloads and metadata in separate files', () async {
    const base = 'http://127.0.0.1:8083';
    final client = _Client(ServerSettings(base, 'test', 'test'));
    addTearDown(client.close);
    final format = BookFormat(
      'JSON',
      'application/json',
      Uri.parse('$base/opds/download/7/json/'),
    );
    const entry = CatalogEntry(id: '7', title: 'JSON Book');
    const library = OfflineLibrary();
    final book = await library.download(client, entry, format);

    expect(await book.file.readAsString(), '42');
    final listed = (await library.list()).single;
    expect(listed.title, entry.title);
    expect(listed.file.path, book.file.path);
  });

  test(
    'prepares a titled share copy without moving the offline book',
    () async {
      final folder = await Directory.systemTemp.createTemp('olson-book-');
      addTearDown(() => folder.delete(recursive: true));
      final book = LocalBook(
        folder,
        'Pride: Prejudice?',
        'Jane Austen',
        'EPUB',
        'application/epub+zip',
      );
      await book.file.writeAsString('ebook data');

      final first = await book.prepareShareCopy();
      expect(paths.basename(first.path), 'Pride_ Prejudice_.epub');
      expect(paths.basename(first.parent.parent.path), 'olson-shares');
      expect(await first.readAsString(), 'ebook data');

      final looseFile = File(paths.join(first.parent.parent.path, 'leftover'));
      await looseFile.writeAsString('old share');
      final second = await book.prepareShareCopy();
      expect(paths.basename(second.path), book.filename);
      expect(first.parent.path, isNot(second.parent.path));
      expect(await first.parent.exists(), isFalse);
      expect(await looseFile.exists(), isFalse);
      expect(await second.readAsString(), 'ebook data');
      expect(await book.file.readAsString(), 'ebook data');
    },
  );

  test('reports a missing source file when preparing a share copy', () async {
    final folder = await Directory.systemTemp.createTemp('olson-book-');
    addTearDown(() => folder.delete(recursive: true));
    final book = LocalBook(
      folder,
      'Missing',
      '',
      'EPUB',
      'application/epub+zip',
    );
    await expectLater(
      book.prepareShareCopy(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test(
    'find and download reuse an offline book after a title change',
    () async {
      const base = 'http://127.0.0.1:8083';
      final client = _Client(ServerSettings(base, 'test', 'test'));
      addTearDown(client.close);
      final format = BookFormat(
        'EPUB',
        'application/epub+zip',
        Uri.parse('$base/opds/download/7/epub/'),
      );
      const library = OfflineLibrary();
      final original = await library.download(
        client,
        const CatalogEntry(id: '7', title: 'Original Title'),
        format,
      );
      await original.writeProgress({'offset': 0.5});

      const renamed = CatalogEntry(id: '7', title: 'New Title');
      final found = await library.find(client, renamed, format);
      expect(found?.file.path, original.file.path);
      expect(await found!.readProgress(), {'offset': 0.5});
      expect(
        (await library.download(client, renamed, format)).file.path,
        original.file.path,
      );
      expect(client.downloads, 1);
      expect(await library.list(), hasLength(1));

      final legacy = await original.file.rename(
        '${original.folder.path}${Platform.pathSeparator}${original.filename}',
      );
      final folder = original.folder.path;
      final separator = Platform.pathSeparator;
      await File(
        '$folder$separator.olson-meta',
      ).rename('$folder${separator}book.json');
      expect(
        (await library.find(client, renamed, format))?.file.path,
        legacy.path,
      );
      expect((await library.list()).single.file.path, legacy.path);
      expect(
        (await library.download(client, renamed, format)).file.path,
        legacy.path,
      );
      expect(client.downloads, 1);
    },
  );
}

class _Client extends CalibreClient {
  _Client(super.settings);

  int downloads = 0;

  @override
  Future<void> download(BookFormat format, File target) async {
    downloads++;
    await target.writeAsString('42');
  }
}
