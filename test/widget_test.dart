import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/calibre.dart';
import 'package:olson_ebooks/main.dart';
import 'package:olson_ebooks/opds.dart';
import 'package:olson_ebooks/storage.dart';

void main() {
  testWidgets(
    'fresh install opens server setup with the Olson library address',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(const OlsonApp());
      await tester.pumpAndSettle();
      expect(find.text('Your library, anywhere'), findsOneWidget);
      await tester.tap(find.text('Connect to server'));
      await tester.pumpAndSettle();
      expect(find.text('Connect your library'), findsOneWidget);
      expect(find.text('http://192.168.6.150:8083'), findsOneWidget);
      expect(
        tester.widgetList<TextField>(find.byType(TextField)).last.obscureText,
        isTrue,
      );
    },
  );

  testWidgets('opens local downloads if the saved server is unreachable', (
    tester,
  ) async {
    final settings = ServerSettings('http://127.0.0.1:8083', '', '');
    const entry = CatalogEntry(id: 'fixture', title: 'Offline book');
    final format = BookFormat(
      'PDF',
      'application/pdf',
      settings.base.resolve('opds/download/1/pdf/'),
    );
    final support = Directory.systemTemp.createTempSync('olson-home-test-');
    addTearDown(() => support.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => support.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    FlutterSecureStorage.setMockInitialValues({
      'olson.server.v1': jsonEncode({
        'url': settings.base.toString(),
        'username': '',
        'password': '',
      }),
    });

    await HttpOverrides.runZoned(() async {
      final client = _FixtureClient(settings);
      addTearDown(client.close);
      await tester.runAsync(() async {
        await const OfflineLibrary().download(client, entry, format);
        await tester.pumpWidget(const OlsonApp());
        await tester.pumpAndSettle();
        for (
          var i = 0;
          i < 100 && find.text(entry.title).evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      expect(find.text('Available offline'), findsOneWidget);
      expect(find.text(entry.title), findsOneWidget);

      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Library unavailable'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Downloads'));
        for (
          var i = 0;
          i < 100 && find.text(entry.title).evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });
      expect(find.text(entry.title), findsOneWidget);
      await tester.tap(find.byTooltip('Download actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove download'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Remove'));
        for (
          var i = 0;
          i < 100 && find.text('Nothing downloaded yet').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });
      expect(find.text('Nothing downloaded yet'), findsOneWidget);
      expect(find.text(entry.title), findsNothing);
    }, createHttpClient: (_) => _UnreachableHttpClient());
  });
}

class _FixtureClient extends CalibreClient {
  _FixtureClient(super.settings);

  @override
  Future<void> download(BookFormat format, File target) async {
    await target.writeAsString('fixture');
  }
}

class _UnreachableHttpClient extends Fake implements HttpClient {
  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    throw const SocketException('Connection refused');
  }

  @override
  void close({bool force = false}) {}
}
