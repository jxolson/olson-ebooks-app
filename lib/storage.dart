import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as paths;
import 'package:path_provider/path_provider.dart';

import 'calibre.dart';
import 'opds.dart';

class SettingsStore {
  const SettingsStore();

  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  static const _key = 'olson.server.v1';

  Future<ServerSettings?> read() async {
    final value = await _storage.read(key: _key);
    if (value == null) return null;
    final data = jsonDecode(value) as Map<String, dynamic>;
    return ServerSettings(
      (data['lan'] ?? data['url']) as String,
      data['username'] as String,
      data['password'] as String,
      tailscaleUrl: data['tailscale'] as String?,
      route: data['route'] == ServerRoute.tailscale.name
          ? ServerRoute.tailscale
          : ServerRoute.lan,
      libraryId: data['libraryId'] == null
          ? null
          : Uri.parse(data['libraryId'] as String),
    );
  }

  Future<void> write(ServerSettings settings) => _storage.write(
    key: _key,
    value: jsonEncode({
      'lan': settings.lan.toString(),
      'tailscale': settings.tailscale?.toString(),
      'route': settings.route.name,
      'libraryId': settings.libraryId.toString(),
      'username': settings.username,
      'password': settings.password,
    }),
  );
}

class LocalBook {
  const LocalBook(
    this.folder,
    this.title,
    this.authors,
    this.format,
    this.mime, {
    this.storedFilename,
  });

  final Directory folder;
  final String title;
  final String authors;
  final String format;
  final String mime;
  final String? storedFilename;

  String get filename {
    var name = title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').trim();
    if (name.length > 100) name = String.fromCharCodes(name.runes.take(80));
    name = name.replaceFirst(RegExp(r'[ .]+$'), '');
    if (name.isEmpty ||
        RegExp(
          r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
          caseSensitive: false,
        ).hasMatch(name)) {
      name = 'Book $name'.trim();
    }
    return '$name.${format.toLowerCase()}';
  }

  File get file => File(
    paths.join(folder.path, storedFilename ?? 'book.${format.toLowerCase()}'),
  );

  Future<File> prepareShareCopy() async {
    final root = await Directory(
      paths.join((await getTemporaryDirectory()).path, 'olson-shares'),
    ).create(recursive: true);
    await for (final previous in root.list(followLinks: false)) {
      await previous.delete(recursive: true);
    }
    final share = await root.createTemp();
    try {
      return await file.copy(paths.join(share.path, filename));
    } on FileSystemException {
      await share.delete(recursive: true);
      rethrow;
    }
  }

  File get _progress => File(paths.join(folder.path, 'progress.json'));

  Future<Map<String, dynamic>> readProgress() async {
    if (!await _progress.exists()) return {};
    try {
      return jsonDecode(await _progress.readAsString()) as Map<String, dynamic>;
    } on FormatException {
      return {};
    }
  }

  Future<void> writeProgress(Map<String, Object> value) async {
    final temp = File('${_progress.path}.tmp');
    await temp.writeAsString(jsonEncode(value), flush: true);
    await temp.rename(_progress.path);
  }
}

class OfflineLibrary {
  const OfflineLibrary();

  File _metadata(Directory folder) =>
      File(paths.join(folder.path, '.olson-meta'));

  Future<Map<String, dynamic>?> _readMetadata(Directory folder) async {
    final current = _metadata(folder);
    final file = await current.exists()
        ? current
        : File(paths.join(folder.path, 'book.json'));
    if (!await file.exists()) return null;
    final data = jsonDecode(await file.readAsString());
    return data is Map<String, dynamic> ? data : null;
  }

  Future<Directory> _root() async => Directory(
    paths.join((await getApplicationSupportDirectory()).path, 'books'),
  ).create(recursive: true);

  Future<LocalBook?> find(
    CalibreClient client,
    CatalogEntry entry,
    BookFormat format,
  ) async {
    final settings = client.settings;
    for (final id in {settings.libraryId, settings.lan, ?settings.tailscale}) {
      final book = await _book(settings, id, entry, format);
      if (await _findFile(book) case final existing?) return existing;
    }
    return null;
  }

  Future<LocalBook?> _findFile(LocalBook book) async {
    if (await book.file.exists()) return book;
    try {
      final data = await _readMetadata(book.folder);
      if (data?['title'] is! String) return null;
      final legacyFilename = LocalBook(
        book.folder,
        data!['title'] as String,
        book.authors,
        book.format,
        book.mime,
      ).filename;
      final legacy = LocalBook(
        book.folder,
        book.title,
        book.authors,
        book.format,
        book.mime,
        storedFilename: legacyFilename,
      );
      return await legacy.file.exists() ? legacy : null;
    } on FormatException {
      return null;
    }
  }

  Future<LocalBook> _book(
    ServerSettings settings,
    Uri libraryId,
    CatalogEntry entry,
    BookFormat format,
  ) async {
    final key = sha256.convert(
      utf8.encode(
        jsonEncode([
          libraryId.toString(),
          settings.username,
          entry.id,
          format.name,
        ]),
      ),
    );
    final folder = Directory(paths.join((await _root()).path, key.toString()));
    return LocalBook(
      folder,
      entry.title,
      entry.authors.join(', '),
      _extension(format.name),
      format.mime,
    );
  }

  String _extension(String format) =>
      RegExp(r'^[A-Z0-9]{1,12}$').hasMatch(format) ? format : 'FILE';

  Future<LocalBook> download(
    CalibreClient client,
    CatalogEntry entry,
    BookFormat format,
  ) async {
    if (await find(client, entry, format) case final existing?) return existing;
    final settings = client.settings;
    final book = await _book(settings, settings.libraryId, entry, format);
    await book.folder.create(recursive: true);
    final partial = File('${book.file.path}.partial');
    try {
      await client.download(format, partial);
      await _metadata(book.folder).writeAsString(
        jsonEncode({
          'title': book.title,
          'authors': book.authors,
          'format': book.format,
          'mime': book.mime,
        }),
        flush: true,
      );
      await partial.rename(book.file.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
    return book;
  }

  Future<List<LocalBook>> list() async {
    final books = <LocalBook>[];
    await for (final folder in (await _root()).list(followLinks: false)) {
      if (folder is! Directory) continue;
      try {
        final data = await _readMetadata(folder);
        if (data == null) continue;
        final book = LocalBook(
          folder,
          data['title'] as String,
          data['authors'] as String,
          _extension(data['format'] as String),
          data['mime'] as String,
        );
        if (await _findFile(book) case final existing?) books.add(existing);
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return books
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  }

  Future<void> remove(LocalBook book) async {
    await book.folder.delete(recursive: true);
  }
}
