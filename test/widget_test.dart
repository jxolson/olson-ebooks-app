import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/calibre.dart';
import 'package:olson_ebooks/main.dart';
import 'package:olson_ebooks/opds.dart';
import 'package:path/path.dart' as paths;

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
