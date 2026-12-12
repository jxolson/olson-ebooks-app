import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html;

import 'opds.dart';

enum ServerRoute {
  lan('LAN'),
  tailscale('Tailscale');

  const ServerRoute(this.label);
  final String label;
}

class ServerSettings {
  ServerSettings(
    String lanUrl,
    String username,
    String password, {
    String? tailscaleUrl,
    ServerRoute route = ServerRoute.lan,
    Uri? libraryId,
  }) : this._routes(
         _parse(lanUrl),
         tailscaleUrl == null || tailscaleUrl.trim().isEmpty
             ? null
             : _parse(tailscaleUrl),
         username,
         password,
         route,
         libraryId,
       );

  ServerSettings._routes(
    this.lan,
    this.tailscale,
    this.username,
    this.password,
    ServerRoute route,
    Uri? libraryId,
  ) : route = tailscale == null ? ServerRoute.lan : route,
      libraryId = libraryId ?? lan;

  final Uri lan;
  final Uri? tailscale;
  final ServerRoute route;
  final Uri libraryId;
  final String username;
  final String password;

  Uri get base => route == ServerRoute.tailscale ? tailscale! : lan;

  ServerSettings withRoute(ServerRoute route) => ServerSettings._routes(
    lan,
    tailscale,
    username,
    password,
    route,
    libraryId,
  );

  ServerSettings keepingLibraryOf(ServerSettings? previous) {
    if (previous == null ||
        (lan != previous.lan &&
            lan != previous.tailscale &&
            (tailscale == null ||
                (tailscale != previous.lan &&
                    tailscale != previous.tailscale)))) {
      return this;
    }
    return ServerSettings._routes(
      lan,
      tailscale,
      username,
      password,
      route,
      previous.libraryId,
    );
  }

  static Uri _parse(String input) {
    final url = Uri.parse(input.trim());
    if (!['http', 'https'].contains(url.scheme) ||
        url.host.isEmpty ||
        url.authority.contains('@') ||
        url.hasQuery ||
        url.hasFragment) {
      throw const FormatException(
        'Enter an HTTP or HTTPS server URL, without credentials or query parameters.',
      );
    }
    final path = url.path
        .replaceFirst(RegExp(r'/opds/?$'), '')
        .replaceFirst(RegExp(r'/+$'), '');
    return url.replace(path: '$path/');
  }
}

class CalibreException implements Exception {
  const CalibreException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  bool get isGatewayUnavailable => statusCode == 502 || statusCode == 504;

  @override
  String toString() => message;
}

class SendOption {
  const SendOption(this.format, this.convert, this.label, this.actionPath);

  final String format;
  final int convert;
  final String label;
  final String actionPath;

  bool matches(BookFormat source) =>
      format == source.name ||
      (format == 'EPUB' &&
          ((convert == 1 && source.name == 'MOBI') ||
              (convert == 2 && source.name == 'AZW3')));
}

typedef _ReaderSession = ({
  int id,
  Map<String, Cookie> cookies,
  String csrf,
  List<SendOption> options,
});

class CalibreClient {
  CalibreClient(
    this.settings, {
    Duration requestTimeout = const Duration(seconds: 25),
  }) : _timeout = requestTimeout,
       _http = HttpClient()..connectionTimeout = _connectTimeout;

  final ServerSettings settings;
  final HttpClient _http;
  final Duration _timeout;
  static const _connectTimeout = Duration(seconds: 12);
  _ReaderSession? _discoveredSend;

  Uri get catalog => settings.base.resolve('opds');

  Uri search(String query) => settings.base
      .resolve('opds/search')
      .replace(queryParameters: {'query': query});

  void close() => _http.close(force: true);

  bool _sameOrigin(Uri uri) =>
      uri.scheme == settings.base.scheme &&
      uri.host == settings.base.host &&
      uri.port == settings.base.port &&
      !uri.authority.contains('@');

  Future<HttpClientResponse> _request(
    Uri uri, {
    bool basic = false,
    Map<String, Cookie>? cookies,
    Map<String, String>? form,
    String? csrf,
  }) async {
    if (!_sameOrigin(uri)) {
      throw const CalibreException(
        'The server supplied a link to a different origin.',
      );
    }
    final HttpClientRequest request;
    try {
      request = await _http.openUrl(form == null ? 'GET' : 'POST', uri);
    } on SocketException catch (error) {
      if (error.message.startsWith('HTTP connection timed out')) {
        throw TimeoutException(error.message, _connectTimeout);
      }
      rethrow;
    }
    request.followRedirects = false;
    if (basic && settings.username.isNotEmpty) {
      final credentials = base64Encode(
        utf8.encode('${settings.username}:${settings.password}'),
      );
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic $credentials',
      );
    }
    if (cookies != null) request.cookies.addAll(cookies.values);
    if (csrf != null) request.headers.set('X-CSRFToken', csrf);
    if (form != null) {
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      final encoded = utf8.encode(Uri(queryParameters: form).query);
      request.contentLength = encoded.length;
      request.add(encoded);
    }
    final HttpClientResponse response;
    try {
      response = await request.close().timeout(_timeout);
    } on TimeoutException catch (error, stack) {
      request.abort(error, stack);
      rethrow;
    }
    if (cookies != null) {
      for (final cookie in response.cookies) {
        if (cookie.maxAge != null && cookie.maxAge! <= 0) {
          cookies.remove(cookie.name);
        } else {
          cookies[cookie.name] = cookie;
        }
      }
    }
    return response;
  }

  Future<(Uri, HttpClientResponse)> _get(
    Uri uri, {
    bool basic = false,
    Map<String, Cookie>? cookies,
  }) async {
    for (var hops = 0; hops < 6; hops++) {
      final response = await _request(uri, basic: basic, cookies: cookies);
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null) {
        return (uri, response);
      }
      await response.drain<void>().timeout(_timeout);
      uri = uri.resolve(location);
    }
    throw const CalibreException('The server redirected too many times.');
  }

  Future<void> _requireOk(HttpClientResponse response) async {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    await response.drain<void>().timeout(_timeout);
    throw CalibreException(switch (response.statusCode) {
      401 => 'Sign-in failed. Check your Calibre-Web username and password.',
      403 => 'Access denied. Check your Calibre-Web account permissions.',
      404 =>
        'The server could not find this item. Check the server address or refresh the library.',
      429 => 'Too many attempts. Wait a moment and try again.',
      _ => 'The server returned HTTP ${response.statusCode}.',
    }, statusCode: response.statusCode);
  }

  Future<String> _text(HttpClientResponse response) =>
      response.timeout(_timeout).transform(utf8.decoder).join();

  Future<CatalogFeed> feed(Uri uri) async {
    final (effective, response) = await _get(uri, basic: true);
    await _requireOk(response);
    try {
      return CatalogFeed.parse(await _text(response), effective);
    } on FormatException {
      throw const CalibreException(
        'The server did not return an OPDS catalog. Check the Calibre-Web server URL.',
      );
    }
  }

  Future<Uint8List> cover(Uri uri) async {
    final (_, response) = await _get(uri, basic: true);
    await _requireOk(response);
    final data = BytesBuilder(copy: false);
    await for (final part in response.timeout(_timeout)) {
      data.add(part);
      if (data.length > 12 * 1024 * 1024) {
        throw const CalibreException('Cover image is too large.');
      }
    }
    return data.takeBytes();
  }

  Future<void> download(BookFormat format, File target) async {
    final (_, response) = await _get(format.url, basic: true);
    await _requireOk(response);
    if (response.headers.contentType?.mimeType == 'text/html') {
      await response.drain<void>().timeout(_timeout);
      throw const CalibreException(
        'The server returned a web page instead of the ebook.',
      );
    }
    final sink = target.openWrite();
    try {
      await sink.addStream(response.timeout(_timeout));
    } finally {
      await sink.close();
    }
  }

  int? _bookId(BookFormat format) {
    if (!_sameOrigin(format.url)) return null;
    final segments = format.url.pathSegments;
    final opds = segments.lastIndexOf('opds');
    if (opds < 0 ||
        segments.length <= opds + 3 ||
        segments[opds + 1] != 'download' ||
        !RegExp(r'^\d+$').hasMatch(segments[opds + 2])) {
      return null;
    }
    return int.tryParse(segments[opds + 2]);
  }

  Future<List<SendOption>> sendOptions(BookFormat format) async {
    _discoveredSend = null;
    final id = _bookId(format);
    if (id == null) return const [];
    final session = await _readerSession(id);
    _discoveredSend = session;
    return session.options;
  }

  Future<String> sendToReader(BookFormat format, {int convert = 0}) async {
    final id = _bookId(format);
    if (id == null || convert < 0) {
      throw const CalibreException(
        'Calibre-Web cannot send this format directly. Download and share it instead.',
      );
    }
    final cached = _discoveredSend;
    _discoveredSend = null;
    final session = cached?.id == id ? cached! : await _readerSession(id);
    final option = session.options
        .where((option) => option.convert == convert && option.matches(format))
        .firstOrNull;
    final Uri target;
    if (option != null) {
      target = settings.base.resolve(option.actionPath);
    } else if (convert == 0 && format.sendable) {
      target = settings.base.resolve('send/$id/${format.name.toLowerCase()}/0');
    } else {
      throw const CalibreException(
        'Calibre-Web does not offer this send option. Choose another format or download a copy.',
      );
    }
    final sent = await _request(
      target,
      cookies: session.cookies,
      form: {'csrf_token': session.csrf},
      csrf: session.csrf,
    );
    await _requireOk(sent);
    return _sendConfirmation(await _text(sent));
  }

  Future<_ReaderSession> _readerSession(int id) async {
    final cookies = <String, Cookie>{};
    final (_, login) = await _get(
      settings.base.resolve('login'),
      cookies: cookies,
    );
    await _requireOk(login);
    final token = _csrf(await _text(login));
    final loggedIn = await _request(
      settings.base.resolve('login'),
      cookies: cookies,
      form: {
        'username': settings.username,
        'password': settings.password,
        'csrf_token': token,
      },
    );
    final location = loggedIn.headers.value(HttpHeaders.locationHeader);
    if (loggedIn.statusCode != 302 && loggedIn.statusCode != 303) {
      await _requireOk(loggedIn);
      await loggedIn.drain<void>().timeout(_timeout);
      throw const CalibreException(
        'Calibre-Web did not accept the web sign-in.',
      );
    }
    await loggedIn.drain<void>().timeout(_timeout);
    if (location == null ||
        settings.base.resolve(location).path.endsWith('/login')) {
      throw const CalibreException(
        'Calibre-Web did not accept the web sign-in.',
      );
    }
    final (pageUrl, page) = await _get(
      settings.base.resolve('book/$id'),
      cookies: cookies,
    );
    await _requireOk(page);
    final body = await _text(page);
    if (pageUrl.path.endsWith('/login')) {
      throw const CalibreException(
        'Calibre-Web did not accept the web sign-in.',
      );
    }
    final bookPage = html.parse(body);
    final prefix = settings.base.resolve('send/$id/').path;
    final suffix = RegExp(r'^([a-zA-Z0-9]{1,12})/(\d+)/?$');
    final options = <SendOption>[];
    final paths = <String>{};
    for (final control in bookPage.querySelectorAll(
      '.sendbtn-form[data-href]',
    )) {
      final href = Uri.tryParse(control.attributes['data-href']!.trim());
      if (href == null || href.path.isEmpty) continue;
      final action = pageUrl.resolveUri(href);
      if (!_sameOrigin(action) ||
          action.hasQuery ||
          action.hasFragment ||
          !action.path.startsWith(prefix)) {
        continue;
      }
      final match = suffix.firstMatch(action.path.substring(prefix.length));
      if (match == null) continue;
      final convert = int.tryParse(match[2]!);
      if (convert == null || !paths.add(action.path)) continue;
      final format = match[1]!.toUpperCase();
      final label = control.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      options.add(
        SendOption(
          format,
          convert,
          label.isEmpty ? 'Send $format' : label,
          action.path,
        ),
      );
    }
    return (
      id: id,
      cookies: cookies,
      csrf: _findCsrf(bookPage) ?? token,
      options: List<SendOption>.unmodifiable(options),
    );
  }

  String _sendConfirmation(String raw) {
    final Object? payload;
    try {
      payload = jsonDecode(raw);
    } on FormatException {
      throw const CalibreException(
        'Calibre-Web did not return a send confirmation.',
      );
    }
    final results = payload is List ? payload : [payload];
    for (final result in results) {
      if (result is! Map) continue;
      final message = result['message'];
      if (result['type'] != 'success' && message is String) {
        throw CalibreException(message);
      }
    }
    for (final result in results) {
      if (result is Map &&
          result['type'] == 'success' &&
          result['message'] is String) {
        return result['message'] as String;
      }
    }
    throw const CalibreException(
      'Calibre-Web did not return a send confirmation.',
    );
  }

  String _csrf(String body) {
    final token = _findCsrf(html.parse(body));
    if (token == null) {
      throw const CalibreException(
        'Calibre-Web did not supply a web session token.',
      );
    }
    return token;
  }

  String? _findCsrf(html_dom.Document doc) {
    final token =
        doc.querySelector('input[name="csrf_token"]')?.attributes['value'] ??
        doc.querySelector('meta[name="csrf-token"]')?.attributes['content'];
    return token == null || token.isEmpty ? null : token;
  }
}
