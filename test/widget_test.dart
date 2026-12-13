import 'dart:async';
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
import 'package:path/path.dart' as paths;

void main() {
  testWidgets(
    'fresh install opens server setup with the Olson library address',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(800, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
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

  group('book handoff', () {
    late Directory folder;
    late _Client client;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    const fileSelector = MethodChannel('plugins.flutter.io/file_selector');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final pdf = _format('PDF');
    final epub = _format('EPUB');
    final mobi = _format('MOBI');

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('olson-widget-');
      client = _Client();
    });

    tearDown(() async {
      client.close();
      await folder.delete(recursive: true);
    });

    Future<void> showDetail(
      WidgetTester tester,
      List<BookFormat> formats,
    ) async {
      messenger.setMockMethodCallHandler(
        pathProvider,
        (_) async => folder.path,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BookDetail(
            client: client,
            book: CatalogEntry(
              id: '7',
              title: 'Pride and Prejudice',
              formats: formats,
            ),
          ),
        ),
      );
    }

    testWidgets(
      'defaults to EPUB, changes the action format, and marks offline copies',
      (tester) async {
        await showDetail(tester, [pdf, epub, mobi]);
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'EPUB'))
              .selected,
          isTrue,
        );
        expect(find.text('Read'), findsOneWidget);
        expect(find.text('Send to Kindle / e-reader'), findsOneWidget);
        expect(find.textContaining('queues delivery'), findsOneWidget);
        expect(
          find.text('Share / Apple Books…'),
          Platform.isLinux ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('Export copy…'),
          Platform.isIOS ? findsNothing : findsOneWidget,
        );

        await tester.tap(find.widgetWithText(ChoiceChip, 'PDF'));
        await tester.pump();
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'PDF'))
              .selected,
          isTrue,
        );
        await tester.tap(find.text('Send to Kindle / e-reader'));
        await tester.pump();
        expect(client.sent, [(pdf, 0)]);
        expect(find.text('Book queued'), findsOneWidget);

        await _tapAndWait(tester, 'Download', 'PDF · Saved offline');
        expect(find.text('Download'), findsNothing);
        final selected = tester.widget<ChoiceChip>(
          find.widgetWithText(ChoiceChip, 'PDF'),
        );
        expect((selected.avatar as Icon).semanticLabel, 'Saved offline');
      },
    );

    testWidgets(
      'falls back to the first format and sends an advertised conversion',
      (tester) async {
        client.options = const [
          SendOption('EPUB', 1, 'Convert MOBI to EPUB', '/send/7/epub/1'),
        ];
        await showDetail(tester, [mobi, pdf]);
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'MOBI'))
              .selected,
          isTrue,
        );
        expect(find.text('Read'), findsNothing);
        expect(find.text('Send to Kindle / e-reader'), findsNothing);
        await tester.tap(find.text('Check Kindle conversion…'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Convert MOBI to EPUB'));
        await tester.pumpAndSettle();
        expect(client.sent, [(mobi, 1)]);
      },
    );

    testWidgets('explains missing formats and unavailable conversion', (
      tester,
    ) async {
      await showDetail(tester, [mobi]);
      await tester.tap(find.text('Check Kindle conversion…'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('does not offer conversion for MOBI'),
        findsOneWidget,
      );
      expect(client.sent, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await showDetail(tester, []);
      expect(find.text('No ebook formats are available.'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
    });

    testWidgets('exports a copy and confirms the chosen filename', (
      tester,
    ) async {
      await showDetail(tester, [pdf]);
      final target = paths.join(folder.path, 'My renamed book.pdf');
      messenger.setMockMethodCallHandler(fileSelector, (call) async {
        expect(call.method, 'getSavePath');
        expect(call.arguments['suggestedName'], 'Pride and Prejudice.pdf');
        return target;
      });
      await _tapAndWait(tester, 'Export copy…', 'Saved "My renamed book.pdf"');
      expect(File(target).readAsStringSync(), 'PDF ebook');
    }, skip: Platform.isIOS);

    testWidgets('describes an unwritable export as a local file error', (
      tester,
    ) async {
      await showDetail(tester, [pdf]);
      messenger.setMockMethodCallHandler(
        fileSelector,
        (_) async => paths.join(folder.path, 'missing', 'Book.pdf'),
      );
      await _tapAndWait(
        tester,
        'Export copy…',
        'Could not save a copy to that location. Choose another folder and try again.',
      );
      expect(find.textContaining('Check the connection'), findsNothing);
    }, skip: Platform.isIOS);

    testWidgets('describes a failed save picker as a device error', (
      tester,
    ) async {
      await showDetail(tester, [pdf]);
      messenger.setMockMethodCallHandler(fileSelector, (_) async {
        throw PlatformException(code: 'save-picker-failed');
      });
      await _tapAndWait(
        tester,
        'Export copy…',
        'Could not open the save dialog on this device.',
      );
      expect(find.textContaining('Check the connection'), findsNothing);
    }, skip: Platform.isIOS);
  });

  testWidgets(
    'sets up and switches routes, retaining the active route on failure',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final fixture = _CatalogFixture();
      await _start(tester, fixture);
      await _tap(tester, find.text('Connect to server'));
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'http://lan.test:8083');
      await tester.enterText(fields.at(1), 'http://tailscale.test:8083');
      await _tap(tester, find.text('Connect and save'));
      expect(find.text('LAN library'), findsOneWidget);

      await _tap(tester, find.byTooltip('Switch connection'));
      await _tap(tester, _routeItem(ServerRoute.tailscale));
      expect(find.text('Tailscale library'), findsOneWidget);
      expect(
        (await const SettingsStore().read())?.route,
        ServerRoute.tailscale,
      );

      fixture.unavailableRoute = ServerRoute.lan;
      await _tap(tester, find.byTooltip('Switch connection'));
      await _tap(tester, _routeItem(ServerRoute.lan));
      expect(find.textContaining('Still using Tailscale'), findsOneWidget);
      expect(find.text('Tailscale library'), findsOneWidget);
      expect(
        (await const SettingsStore().read())?.route,
        ServerRoute.tailscale,
      );
    },
  );

  testWidgets('search back and clear return to the nested shelf', (
    tester,
  ) async {
    await _savedSettings();
    await _start(tester, _CatalogFixture());
    await _tap(tester, find.text('Authors'));
    await _tap(tester, find.text('Mary Shelley'));
    expect(find.text('Frankenstein'), findsOneWidget);

    await _search(tester, 'Austen');
    expect(find.text('Pride and Prejudice'), findsOneWidget);
    expect(find.byTooltip('Clear search'), findsOneWidget);
    await _tap(tester, find.byTooltip('Back to previous shelf'));
    expect(find.text('Mary Shelley'), findsWidgets);
    expect(find.text('Frankenstein'), findsOneWidget);

    await _search(tester, 'No matches here');
    expect(find.text('No search matches'), findsOneWidget);
    await _tap(tester, find.text('Clear search'));
    expect(find.text('Frankenstein'), findsOneWidget);
    await _tap(tester, find.byTooltip('Back to previous shelf'));
    expect(find.text('Mary Shelley'), findsOneWidget);
    expect(find.text('Frankenstein'), findsNothing);
  });

  testWidgets('a format filter can be cleared and resets on shelf navigation', (
    tester,
  ) async {
    await _savedSettings();
    await _start(tester, _CatalogFixture());
    expect(
      find.text('Sort and format filter apply to loaded pages.'),
      findsOneWidget,
    );
    await _tap(tester, find.byTooltip('Filter by format'));
    await _tap(tester, find.text('PDF'));
    expect(find.text('No PDF books on the loaded pages'), findsOneWidget);
    await _tap(tester, find.text('Clear filter'));
    expect(find.text('Frankenstein'), findsOneWidget);

    await _tap(tester, find.byTooltip('Filter by format'));
    await _tap(tester, find.text('PDF'));
    await _tap(tester, find.text('Authors'));
    await _tap(tester, find.text('Mary Shelley'));
    expect(find.text('Frankenstein'), findsOneWidget);
    expect(find.text('All formats'), findsOneWidget);
    await _tap(tester, find.text('Series'));
    expect(find.text('This shelf is empty'), findsOneWidget);
  });

  testWidgets('falls back to the root if the optional recent feed fails', (
    tester,
  ) async {
    await _savedSettings();
    await _start(tester, _CatalogFixture()..recentFails = true);
    expect(find.text('Library catalog'), findsOneWidget);
    expect(find.text('Library unavailable'), findsNothing);
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Authors'));
    expect(find.text('Mary Shelley'), findsOneWidget);
  });

  testWidgets('distinguishes an empty library from a timeout with recovery', (
    tester,
  ) async {
    await _savedSettings();
    final fixture = _CatalogFixture()..unavailableRoute = ServerRoute.lan;
    await _start(tester, fixture);
    expect(find.text('Library unavailable'), findsOneWidget);
    expect(find.textContaining('took too long'), findsOneWidget);
    expect(find.text('Server settings'), findsOneWidget);
    fixture
      ..unavailableRoute = null
      ..empty = true;
    await _tap(tester, find.text('Try again'));
    expect(find.text('Your library is empty'), findsOneWidget);
  });

  for (final status in [null, 502, 504]) {
    testWidgets(
      'opens local downloads if the saved server is unreachable ($status)',
      (tester) async {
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
          final client = _OfflineFixtureClient(settings);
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
        }, createHttpClient: (_) => _UnreachableHttpClient(status));
      },
    );
  }

  testWidgets(
    'adapts navigation shell across split-view, tablet portrait, and desktop widths',
    (tester) async {
      await _savedSettings();
      await _start(tester, _CatalogFixture());
      await tester.binding.setSurfaceSize(const Size(375, 812));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);

      await tester.binding.setSurfaceSize(const Size(820, 1020));
      await tester.pumpAndSettle();
      final tabletRail = tester.widget<NavigationRail>(
        find.byType(NavigationRail),
      );
      expect(tabletRail.extended, isFalse);
      expect(tabletRail.labelType, NavigationRailLabelType.all);

      await tester.binding.setSurfaceSize(const Size(1200, 760));
      await tester.pumpAndSettle();
      final desktopRail = tester.widget<NavigationRail>(
        find.byType(NavigationRail),
      );
      expect(desktopRail.extended, isTrue);
      expect(desktopRail.labelType, NavigationRailLabelType.none);
    },
  );

  testWidgets('supports keyboard shortcuts for tabs and search focus', (
    tester,
  ) async {
    await _savedSettings();
    await tester.binding.setSurfaceSize(const Size(1200, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _start(tester, _CatalogFixture());

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Available offline'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Recently added'), findsWidgets);
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.focusNode?.hasFocus, isTrue);
  });

  testWidgets('renders catalog grid at 2x text scale without overflow', (
    tester,
  ) async {
    await _savedSettings();
    await tester.binding.setSurfaceSize(const Size(375, 812));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = _CatalogFixture();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(375, 812),
          textScaler: TextScaler.linear(2.0),
        ),
        child: OlsonApp(createClient: fixture.client),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Recently added'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Frankenstein'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Frankenstein'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _savedSettings() async {
  FlutterSecureStorage.setMockInitialValues({});
  await const SettingsStore().write(
    ServerSettings('http://lan.test:8083', '', ''),
  );
}

Finder _routeItem(ServerRoute route) => find.byWidgetPredicate(
  (widget) =>
      widget is CheckedPopupMenuItem<ServerRoute> && widget.value == route,
);

Future<void> _start(WidgetTester tester, _CatalogFixture fixture) async {
  await tester.binding.setSurfaceSize(const Size(1000, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(OlsonApp(createClient: fixture.client));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await _tap(tester, find.byTooltip('Search'));
}

class _CatalogFixture {
  ServerRoute? unavailableRoute;
  bool recentFails = false;
  bool empty = false;

  CalibreClient client(ServerSettings settings) =>
      _FixtureClient(settings, this);
}

class _FixtureClient extends CalibreClient {
  _FixtureClient(super.settings, this.fixture);

  final _CatalogFixture fixture;

  @override
  Future<CatalogFeed> feed(Uri uri) async {
    if (settings.route == fixture.unavailableRoute) {
      throw TimeoutException('Fixture timeout');
    }
    final title = '${settings.route.label} library';
    final base = settings.base;
    CatalogEntry shelf(String name, String path) =>
        CatalogEntry(id: path, title: name, subsection: base.resolve(path));
    CatalogEntry book(String name) => CatalogEntry(
      id: name,
      title: name,
      formats: [
        BookFormat(
          'EPUB',
          'application/epub+zip',
          base.resolve('opds/download'),
        ),
      ],
    );
    return CatalogFeed(title, switch (uri.path) {
      '/opds' when !fixture.empty => [
        shelf('Recently added', 'opds/new/'),
        shelf('Authors', 'opds/author'),
        shelf('Series', 'opds/series'),
      ],
      '/opds/new/' when fixture.recentFails => throw const CalibreException(
        'Recent shelf unavailable',
      ),
      '/opds/new/' || '/opds/author/1' => [book('Frankenstein')],
      '/opds/author' => [shelf('Mary Shelley', 'opds/author/1')],
      '/opds/search' when uri.queryParameters['query'] == 'Austen' => [
        book('Pride and Prejudice'),
      ],
      _ => [],
    }, null);
  }
}

const _origin = 'http://127.0.0.1:8083';

BookFormat _format(String name) => BookFormat(
  name,
  'application/octet-stream',
  Uri.parse('$_origin/opds/download/7/${name.toLowerCase()}/'),
);

class _Client extends CalibreClient {
  _Client() : super(ServerSettings(_origin, '', ''));

  final sent = <(BookFormat, int)>[];
  List<SendOption> options = const [];

  @override
  Future<void> download(BookFormat format, File target) =>
      target.writeAsString('${format.name} ebook');

  @override
  Future<List<SendOption>> sendOptions(BookFormat format) async => options;

  @override
  Future<String> sendToReader(BookFormat format, {int convert = 0}) async {
    sent.add((format, convert));
    return 'Book queued';
  }
}

Future<void> _tapAndWait(
  WidgetTester tester,
  String label,
  String result,
) async {
  final expected = find.text(result);
  await tester.runAsync(() async {
    await tester.tap(find.text(label));
    for (var attempt = 0; attempt < 100 && !tester.any(expected); attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  expect(expected, findsOneWidget);
}

class _OfflineFixtureClient extends CalibreClient {
  _OfflineFixtureClient(super.settings);

  @override
  Future<void> download(BookFormat format, File target) async {
    await target.writeAsString('fixture');
  }
}

class _UnreachableHttpClient extends Fake implements HttpClient {
  _UnreachableHttpClient(this.status);

  final int? status;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final code = status;
    if (code == null) throw const SocketException('Connection refused');
    return _GatewayRequest(code);
  }

  @override
  void close({bool force = false}) {}
}

class _GatewayRequest extends Fake implements HttpClientRequest {
  _GatewayRequest(this.status);

  final int status;

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => _GatewayResponse(status);
}

class _GatewayResponse extends Fake implements HttpClientResponse {
  _GatewayResponse(this.statusCode);

  @override
  final int statusCode;

  @override
  HttpHeaders get headers => _EmptyHeaders();

  @override
  Future<E> drain<E>([E? futureValue]) =>
      const Stream<List<int>>.empty().drain(futureValue);
}

class _EmptyHeaders extends Fake implements HttpHeaders {
  @override
  String? value(String name) => null;
}
