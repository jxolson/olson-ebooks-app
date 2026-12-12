import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/calibre.dart';
import 'package:olson_ebooks/opds.dart';

void main() {
  late HttpServer server;
  late CalibreClient client;
  late String origin;
  late BookFormat epub;
  late bool smtp;
  late String sendControls;
  late List<String> events;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = 'http://127.0.0.1:${server.port}';
    client = CalibreClient(
      ServerSettings('$origin/books/opds/', 'reader', 'test pass & +'),
    );
    epub = BookFormat(
      'EPUB',
      'application/epub+zip',
      Uri.parse('$origin/books/opds/download/7/epub/'),
    );
    smtp = false;
    sendControls = '';
    events = [];
    server.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      final cookie = request.cookies
          .where((cookie) => cookie.name == 'session')
          .firstOrNull
          ?.value;
      events.add('${request.method} $path');
      if (path.startsWith('/books/opds')) {
        final expected =
            'Basic ${base64Encode(utf8.encode('reader:test pass & +'))}';
        if (request.headers.value('authorization') != expected ||
            request.cookies.isNotEmpty) {
          response.statusCode = 401;
        } else if (path == '/books/opds/redirect') {
          response.redirect(Uri.parse('https://outside.example/other'));
          return;
        } else if (path == '/books/opds/login-page') {
          response.headers.contentType = ContentType.html;
          response.write('<!doctype html><html><input type="password">');
        } else if (path == epub.url.path) {
          response.headers.contentType = ContentType('application', 'epub+zip');
          response.add([4, 2]);
        } else {
          response.write(
            '<feed><title>${request.uri.queryParameters['query'] ?? 'Library'}</title></feed>',
          );
        }
      } else if (request.headers.value('authorization') != null) {
        response.statusCode = 400;
      } else if (path == '/books/login' && request.method == 'GET') {
        response.cookies.add(Cookie('session', 'pre'));
        response.write(
          '<input type="hidden" name="csrf_token" value="login-token">',
        );
      } else if (path == '/books/login') {
        final form = Uri.splitQueryString(
          await utf8.decoder.bind(request).join(),
        );
        if (request.contentLength <= 0 ||
            cookie != 'pre' ||
            form['csrf_token'] != 'login-token' ||
            form['username'] != 'reader' ||
            form['password'] != 'test pass & +') {
          response.statusCode = 401;
        } else {
          response.cookies.add(Cookie('session', 'logged-in'));
          response.statusCode = 302;
          response.headers.set('location', '/books/');
        }
      } else if (path == '/books/book/7' && cookie == 'logged-in') {
        if (smtp) {
          response.write('<input name="csrf_token" value="updated-token">');
        }
        response.write(sendControls);
      } else if ([
            '/books/send/7/epub/0',
            '/books/send/7/mobi/1',
            '/books/send/7/Epub/2',
          ].contains(path) &&
          request.method == 'POST' &&
          cookie == 'logged-in') {
        final form = Uri.splitQueryString(
          await utf8.decoder.bind(request).join(),
        );
        final expected = smtp ? 'updated-token' : 'login-token';
        if (form['csrf_token'] != expected ||
            request.headers.value('x-csrftoken') != expected) {
          response.statusCode = 400;
        } else {
          response.write(
            jsonEncode(
              smtp
                  ? [
                      {'type': 'success', 'message': 'Book queued'},
                    ]
                  : {
                      'type': 'danger',
                      'message':
                          'Please configure the SMTP mail settings first...',
                    },
            ),
          );
        }
      } else {
        response.statusCode = 404;
      }
      await response.close();
    });
  });

  tearDown(() async {
    client.close();
    await server.close(force: true);
  });

  test(
    'uses Basic Auth for the scoped catalog, encoded search and download',
    () async {
      expect((await client.feed(client.catalog)).title, 'Library');
      expect(
        (await client.feed(client.search('two + books'))).title,
        'two + books',
      );
      final folder = await Directory.systemTemp.createTemp('olson-test-');
      addTearDown(() => folder.delete(recursive: true));
      final target = File('${folder.path}/book.epub');
      await client.download(epub, target);
      expect(await target.readAsBytes(), [4, 2]);
    },
  );

  test('discovers scoped send actions, labels and conversion IDs', () async {
    sendControls =
        '''
      <button class="sendbtn-form" data-href="/books/send/7/epub/0">Send EPUB</button>
      <a class="sendbtn-form" data-href="../send/7/mobi/1"> Convert MOBI
        to EPUB </a>
      <a class="sendbtn-form" data-href="$origin/books/send/7/Epub/2"></a>
      <a class="sendbtn-form" data-href="/books/send/7/epub/0">Duplicate</a>
      <a class="sendbtn-form" data-href="/books/send/8/epub/1">Other book</a>
      <a class="sendbtn-form" data-href="/send/7/epub/1">Other base</a>
      <a class="sendbtn-form" data-href="https://outside.example/books/send/7/epub/4">Other origin</a>
      <a class="sendbtn-form" data-href="/books/send/7/epub/nope">Invalid</a>
      <a data-href="/books/send/7/epub/3">Not a send control</a>
    ''';
    final options = await client.sendOptions(epub);
    expect(options.map((o) => (o.format, o.convert, o.label, o.actionPath)), [
      ('EPUB', 0, 'Send EPUB', '/books/send/7/epub/0'),
      ('MOBI', 1, 'Convert MOBI to EPUB', '/books/send/7/mobi/1'),
      ('EPUB', 2, 'Send EPUB', '/books/send/7/Epub/2'),
    ]);
  });

  test('posts the advertised action for a chosen conversion', () async {
    smtp = true;
    sendControls = '''
      <a class="sendbtn-form" data-href="/books/send/7/mobi/1">Convert MOBI</a>
      <a class="sendbtn-form" data-href="/books/send/7/Epub/2">Convert AZW3</a>
    ''';
    final mobi = BookFormat(
      'MOBI',
      'application/x-mobipocket-ebook',
      Uri.parse('$origin/books/opds/download/7/mobi/'),
    );
    final azw3 = BookFormat(
      'AZW3',
      'application/octet-stream',
      Uri.parse('$origin/books/opds/download/7/azw3/'),
    );
    expect(await client.sendOptions(mobi), hasLength(2));
    expect(await client.sendToReader(mobi, convert: 1), 'Book queued');
    expect(await client.sendToReader(azw3, convert: 2), 'Book queued');
    expect(events, [
      'GET /books/login',
      'POST /books/login',
      'GET /books/book/7',
      'POST /books/send/7/mobi/1',
      'GET /books/login',
      'POST /books/login',
      'GET /books/book/7',
      'POST /books/send/7/Epub/2',
    ]);
  });

  test(
    'returns no options and does not post an unadvertised conversion',
    () async {
      final unrelated = BookFormat(
        'EPUB',
        epub.mime,
        Uri.parse('$origin/other'),
      );
      expect(await client.sendOptions(unrelated), isEmpty);
      expect(events, isEmpty);
      expect(await client.sendOptions(epub), isEmpty);
      await expectLater(
        client.sendToReader(epub, convert: 1),
        throwsA(isA<CalibreException>()),
      );
      expect(events, [
        'GET /books/login',
        'POST /books/login',
        'GET /books/book/7',
      ]);
    },
  );

  test(
    'rejects cross-origin links and redirects before sending credentials',
    () async {
      await expectLater(
        client.cover(Uri.parse('https://outside.example/cover')),
        throwsA(isA<CalibreException>()),
      );
      await expectLater(
        client.feed(client.catalog.replace(path: '/books/opds/redirect')),
        throwsA(isA<CalibreException>()),
      );
      expect(events, ['GET /books/opds/redirect']);
    },
  );

  test(
    'distinguishes an authentication error from a non-OPDS response',
    () async {
      final anonymous = CalibreClient(ServerSettings('$origin/books', '', ''));
      addTearDown(anonymous.close);
      await expectLater(
        anonymous.feed(anonymous.catalog),
        throwsA(
          isA<CalibreException>().having(
            (error) => error.message,
            'message',
            contains('Sign-in failed'),
          ),
        ),
      );
      await expectLater(
        client.feed(client.catalog.resolve('opds/login-page')),
        throwsA(
          isA<CalibreException>().having(
            (error) => error.message,
            'message',
            contains('did not return an OPDS catalog'),
          ),
        ),
      );
    },
  );

  test(
    'response timeout closes the stalled connection and allows retry',
    () async {
      final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => slowServer.close(force: true));
      final disconnected = Completer<void>();
      Socket? stalled;
      addTearDown(() => stalled?.destroy());
      slowServer.listen((request) async {
        if (request.uri.path == '/opds/slow') {
          stalled = await request.response.detachSocket(writeHeaders: false);
          stalled!.listen((_) {}, onDone: disconnected.complete);
        } else {
          request.response.write('<feed><title>Recovered</title></feed>');
          await request.response.close();
        }
      });
      final slowClient = CalibreClient(
        ServerSettings('http://127.0.0.1:${slowServer.port}', '', ''),
        requestTimeout: const Duration(milliseconds: 500),
      );
      addTearDown(slowClient.close);

      await expectLater(
        slowClient.feed(slowClient.catalog.resolve('opds/slow')),
        throwsA(isA<TimeoutException>()),
      );
      expect(stalled, isNotNull);
      await disconnected.future.timeout(const Duration(seconds: 2));
      expect((await slowClient.feed(slowClient.catalog)).title, 'Recovered');
    },
  );

  test(
    'posts web login plus CSRF, surfaces SMTP error, and reads queue confirmation',
    () async {
      await expectLater(
        client.sendToReader(epub),
        throwsA(
          isA<CalibreException>().having(
            (error) => error.message,
            'message',
            'Please configure the SMTP mail settings first...',
          ),
        ),
      );
      smtp = true;
      expect(await client.sendToReader(epub), 'Book queued');
      expect(events, [
        'GET /books/login',
        'POST /books/login',
        'GET /books/book/7',
        'POST /books/send/7/epub/0',
        'GET /books/login',
        'POST /books/login',
        'GET /books/book/7',
        'POST /books/send/7/epub/0',
      ]);
    },
  );
}
