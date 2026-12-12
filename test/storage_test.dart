import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/calibre.dart';
import 'package:olson_ebooks/opds.dart';
import 'package:olson_ebooks/storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'find and download reuse an offline book after a title change',
    () async {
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
    await target.writeAsBytes([42]);
  }
}
