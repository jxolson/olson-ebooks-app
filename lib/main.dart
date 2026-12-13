import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, PlatformException, TextInput;
import 'package:path/path.dart' as paths;
import 'package:share_plus/share_plus.dart';

import 'calibre.dart';
import 'opds.dart';
import 'reader.dart';
import 'storage.dart';

void main() => runApp(const OlsonApp());

const _offline = OfflineLibrary();
const _settings = SettingsStore();
const _green = Color(0xff21594a);
const _paper = Color(0xfff7f6ef);
const _shareLabel = 'Share / Apple Books…';
const _exportLabel = 'Export copy…';

class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.trackpad,
  };
}

class OlsonApp extends StatelessWidget {
  const OlsonApp({super.key, this.createClient = CalibreClient.new});

  final CalibreClient Function(ServerSettings) createClient;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Olson EBooks',
    debugShowCheckedModeBanner: false,
    scrollBehavior: const _AppScrollBehavior(),
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: _green, surface: _paper),
      scaffoldBackgroundColor: _paper,
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: _paper,
        surfaceTintColor: Colors.transparent,
      ),
    ),
    home: _Home(createClient: createClient),
  );
}

String _problem(Object error) => switch (error) {
  TimeoutException() =>
    'The server took too long to respond. Check your network and try again.',
  SocketException() =>
    'Could not reach the server. Connect to your home network or Tailscale and check the address.',
  CalibreException() => error.message,
  FormatException() => error.message,
  _ => 'Something went wrong. Check the connection or try again.',
};

void _notice(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class _Home extends StatefulWidget {
  const _Home({required this.createClient});
  final CalibreClient Function(ServerSettings) createClient;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _catalogScroll = ScrollController();
  final _downloadScroll = ScrollController();
  CalibreClient? _client;
  CatalogFeed? _root;
  CatalogFeed? _feed;
  Uri? _active;
  final _path = <(String, Uri)>[];
  final _covers = <Uri, Future<Uint8List>>{};
  List<CatalogEntry> _entries = [];
  var _offlineTab = false;
  var _grid = true;
  var _loading = true;
  var _more = false;
  var _switching = false;
  var _showingRecent = false;
  var _sort = 'Server order';
  String? _format;
  String? _query;
  String? _error;
  int _request = 0;
  bool _selectedTab = false;
  late Future<List<LocalBook>> _downloads;

  @override
  void initState() {
    super.initState();
    _downloads = _offline.list();
    _restore();
  }

  Future<void> _restore() async {
    try {
      final settings = await _settings.read();
      if (!mounted) return;
      if (settings != null) {
        await _connect(widget.createClient(settings), restoring: true);
      } else {
        setState(() => _loading = false);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error =
              'Could not open secure credential storage. Check that your system keychain is available.';
        });
      }
    }
  }

  Future<void> _connect(
    CalibreClient client, {
    CatalogFeed? root,
    bool restoring = false,
  }) async {
    _client?.close();
    _client = client;
    _root = root;
    _covers.clear();
    _path.clear();
    _search.clear();
    _query = null;
    _format = null;
    await _open(null, restoring: restoring);
  }

  Future<void> _open(Uri? url, {bool restoring = false}) async {
    final client = _client;
    if (client == null) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _more = false;
      _error = null;
      _entries = [];
      _feed = null;
      _active = url;
      _showingRecent = false;
    });
    try {
      final root = _root ?? await client.feed(client.catalog);
      final recent = root.entries
          .where((entry) => _isRecent(entry.subsection))
          .firstOrNull
          ?.subsection;
      var feed = root;
      if (url != null) {
        feed = await client.feed(url);
      } else if (recent != null) {
        try {
          feed = await client.feed(recent);
        } on Exception {
          feed = root;
        }
      }
      if (!mounted || request != _request) return;
      setState(() {
        _root = root;
        _entries = feed.entries;
        _feed = feed;
        _showingRecent = url == null && !identical(feed, root);
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = _problem(error);
        _loading = false;
      });
      if (restoring &&
          (error is SocketException ||
              error is TimeoutException ||
              error is CalibreException && error.isGatewayUnavailable)) {
        await _showDownloadsIfAvailable(request);
      }
    }
  }

  Future<void> _showDownloadsIfAvailable(int request) async {
    try {
      final downloads = await _downloads;
      if (mounted &&
          request == _request &&
          !_selectedTab &&
          downloads.isNotEmpty) {
        setState(() => _offlineTab = true);
      }
    } on Exception {
      // Keep the catalog error and leave Downloads available for manual retry.
    }
  }

  void _selectTab(int index) => setState(() {
    _selectedTab = true;
    _offlineTab = index == 1;
  });

  Future<void> _next() async {
    final url = _feed?.next;
    if (url == null || _more) return;
    final generation = _request;
    setState(() => _more = true);
    try {
      final result = await _client!.feed(url);
      if (!mounted || generation != _request) return;
      setState(() {
        final keys = _entries.map((entry) => entry.id).toSet();
        _entries = [
          ..._entries,
          ...result.entries.where((entry) => keys.add(entry.id)),
        ];
        _feed = result.next == url
            ? CatalogFeed(result.title, result.entries, null)
            : result;
      });
    } catch (error) {
      if (mounted && generation == _request) _notice(context, _problem(error));
    } finally {
      if (mounted && generation == _request) setState(() => _more = false);
    }
  }

  void _browse(String title, Uri url, {bool topLevel = false}) {
    if (topLevel) _path.clear();
    if (topLevel || _query != null) {
      _query = null;
      _search.clear();
    }
    _format = null;
    _path.add((title, url));
    _open(url);
  }

  void _back() {
    if (_query != null) {
      _clearSearch();
      return;
    }
    if (_path.isNotEmpty) _path.removeLast();
    _search.clear();
    _format = null;
    _open(_path.lastOrNull?.$2);
  }

  void _clearSearch() {
    _search.clear();
    if (_query == null) {
      setState(() {});
      return;
    }
    _query = null;
    _format = null;
    _open(_path.lastOrNull?.$2);
  }

  void _submit(String input) {
    final query = input.trim();
    if (query.isEmpty) {
      _clearSearch();
      return;
    }
    if (_query != query) _format = null;
    _query = query;
    _open(_client!.search(query));
  }

  Future<void> _setup() async {
    final result = await Navigator.push<(CalibreClient, CatalogFeed)>(
      context,
      MaterialPageRoute(
        builder: (_) => _Setup(
          initial: _client?.settings,
          createClient: widget.createClient,
        ),
      ),
    );
    if (result == null) return;
    if (!mounted) {
      result.$1.close();
      return;
    }
    _offlineTab = false;
    await _connect(result.$1, root: result.$2);
  }

  Future<void> _switchRoute(ServerRoute route) async {
    final previous = _client!.settings;
    if (_switching || route == previous.route) return;
    setState(() => _switching = true);
    final settings = previous.withRoute(route);
    CalibreClient? candidate;
    try {
      candidate = widget.createClient(settings);
      final root = await candidate.feed(candidate.catalog);
      if (!mounted) return;
      await _saveSettings(settings);
      if (!mounted) return;
      final connected = candidate;
      candidate = null;
      await _connect(connected, root: root);
    } catch (error) {
      if (mounted) {
        _notice(
          context,
          'Could not switch to ${route.label}. Still using '
          '${previous.route.label}. ${_problem(error)}',
        );
      }
    } finally {
      candidate?.close();
      if (mounted) setState(() => _switching = false);
    }
  }

  void _reloadDownloads() {
    final downloads = _offline.list();
    setState(() {
      _downloads = downloads;
    });
  }

  Future<void> _showBook(CatalogEntry entry) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            BookDetail(client: _client!, book: entry, cover: _coverFor(entry)),
      ),
    );
    if (mounted) _reloadDownloads();
  }

  Future<Uint8List>? _coverFor(CatalogEntry entry) {
    final uri = entry.cover;
    return uri == null
        ? null
        : _covers.putIfAbsent(uri, () => _client!.cover(uri));
  }

  void _focusSearch() {
    if (_client == null) return;
    void selectField() {
      if (!mounted) return;
      _searchFocus.requestFocus();
      _search.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _search.text.length,
      );
    }

    if (_offlineTab) {
      setState(() {
        _offlineTab = false;
        _selectedTab = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => selectField());
    } else {
      selectField();
    }
  }

  void _refreshCurrent() {
    if (_offlineTab) {
      _reloadDownloads();
    } else if (_client != null) {
      _root = null;
      _open(_active);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _catalogScroll.dispose();
    _downloadScroll.dispose();
    _client?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyF, control: true):
          _focusSearch,
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _focusSearch,
      const SingleActivator(LogicalKeyboardKey.keyR, control: true):
          _refreshCurrent,
      const SingleActivator(LogicalKeyboardKey.keyR, meta: true):
          _refreshCurrent,
      const SingleActivator(LogicalKeyboardKey.f5): _refreshCurrent,
      const SingleActivator(LogicalKeyboardKey.comma, control: true): () {
        if (!_switching) _setup();
      },
      const SingleActivator(LogicalKeyboardKey.comma, meta: true): () {
        if (!_switching) _setup();
      },
      const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
          _selectTab(0),
      const SingleActivator(LogicalKeyboardKey.digit1, meta: true): () =>
          _selectTab(0),
      const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
          _selectTab(1),
      const SingleActivator(LogicalKeyboardKey.digit2, meta: true): () =>
          _selectTab(1),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
        if (!_offlineTab && (_path.isNotEmpty || _query != null)) _back();
      },
      const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): () {
        if (!_offlineTab && (_path.isNotEmpty || _query != null)) _back();
      },
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (_searchFocus.hasFocus) {
          if (_search.text.isNotEmpty || _query != null) {
            _clearSearch();
          }
          _searchFocus.unfocus();
        } else if (!_offlineTab && (_path.isNotEmpty || _query != null)) {
          _back();
        }
      },
    },
    child: Focus(
      autofocus: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 760;
          final extended = constraints.maxWidth >= 1000;
          return Scaffold(
            appBar: AppBar(
              title: const Text(
                'Olson EBooks',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
                ),
              ),
              actions: [
                if (_client?.settings case final settings?)
                  PopupMenuButton<ServerRoute>(
                    tooltip: 'Switch connection',
                    enabled: !_switching,
                    onSelected: _switchRoute,
                    itemBuilder: (_) => [
                      for (final route in ServerRoute.values)
                        CheckedPopupMenuItem(
                          value: route,
                          checked: route == settings.route,
                          enabled:
                              route == ServerRoute.lan ||
                              settings.tailscale != null,
                          child: Text(
                            route == ServerRoute.tailscale &&
                                    settings.tailscale == null
                                ? 'Tailscale (not set up)'
                                : route.label,
                          ),
                        ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          if (_switching)
                            const SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          else
                            const Icon(Icons.lan_outlined, size: 18),
                          const SizedBox(width: 6),
                          Text(settings.route.label),
                          const Icon(Icons.arrow_drop_down),
                        ],
                      ),
                    ),
                  ),
                IconButton(
                  onPressed: _switching ? null : _setup,
                  tooltip: 'Server settings',
                  icon: const Icon(Icons.settings_outlined),
                ),
                const SizedBox(width: 8),
              ],
            ),
            bottomNavigationBar: wide
                ? null
                : NavigationBar(
                    selectedIndex: _offlineTab ? 1 : 0,
                    onDestinationSelected: _selectTab,
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.local_library_outlined),
                        selectedIcon: Icon(Icons.local_library),
                        label: 'Library',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.download_for_offline_outlined),
                        selectedIcon: Icon(Icons.download_for_offline),
                        label: 'Downloads',
                      ),
                    ],
                  ),
            body: Row(
              children: [
                if (wide)
                  NavigationRail(
                    extended: extended,
                    labelType: extended
                        ? NavigationRailLabelType.none
                        : NavigationRailLabelType.all,
                    backgroundColor: _paper,
                    selectedIndex: _offlineTab ? 1 : 0,
                    onDestinationSelected: _selectTab,
                    destinations: const [
                      NavigationRailDestination(
                        icon: Icon(Icons.local_library_outlined),
                        selectedIcon: Icon(Icons.local_library),
                        label: Text('Library'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.download_for_offline_outlined),
                        selectedIcon: Icon(Icons.download_for_offline),
                        label: Text('Downloads'),
                      ),
                    ],
                  ),
                if (wide) const VerticalDivider(width: 1),
                Expanded(
                  child: SafeArea(
                    bottom: wide,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1280),
                        child: _offlineTab ? _downloadView() : _catalogView(),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );

  Widget _catalogView() {
    if (_client == null && !_loading) {
      return _Empty(
        icon: Icons.auto_stories_outlined,
        title: 'Your library, anywhere',
        subtitle:
            _error ??
            'Connect to your Calibre-Web library over your home network or Tailscale.',
        action: FilledButton.icon(
          onPressed: _setup,
          icon: const Icon(Icons.add_link),
          label: const Text('Connect to server'),
        ),
      );
    }
    final navigation = _entries.where(
      (entry) => entry.subsection != null && entry.formats.isEmpty,
    );
    final books = _entries.where((entry) => entry.formats.isNotEmpty).toList();
    switch (_sort) {
      case 'Title':
        books.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
      case 'Author':
        books.sort(
          (a, b) => (a.authors.firstOrNull ?? '').toLowerCase().compareTo(
            (b.authors.firstOrNull ?? '').toLowerCase(),
          ),
        );
      case 'Newest':
        books.sort(
          (a, b) => (b.updated?.millisecondsSinceEpoch ?? 0).compareTo(
            a.updated?.millisecondsSinceEpoch ?? 0,
          ),
        );
    }
    final formats = {
      'EPUB',
      'PDF',
      ?_format,
      for (final book in books)
        for (final format in book.formats) format.name,
    }.toList()..sort();
    final visible = books
        .where(
          (entry) =>
              _format == null ||
              entry.formats.any((format) => format.name == _format),
        )
        .toList();
    final sections =
        _root?.entries.where((entry) => entry.subsection != null).toList() ??
        [];
    final title = _query != null
        ? 'Results for “$_query”'
        : _path.lastOrNull?.$1 ??
              (_showingRecent ? 'Recently added' : 'Library catalog');
    return RefreshIndicator(
      onRefresh: () {
        _root = null;
        return _open(_active);
      },
      child: Scrollbar(
        controller: _catalogScroll,
        child: CustomScrollView(
          controller: _catalogScroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 12, 22, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Masthead(
                      title: _root?.title.isNotEmpty == true
                          ? _root!.title
                          : 'Your reading room',
                      subtitle: 'YOUR PERSONAL LIBRARY',
                      icon: Icons.auto_stories_outlined,
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      enabled: _client != null,
                      textInputAction: TextInputAction.search,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: _submit,
                      decoration: InputDecoration(
                        labelText: 'Search the library',
                        hintText: 'Title, author, or keyword',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_search.text.isNotEmpty || _query != null)
                              IconButton(
                                tooltip: 'Clear search',
                                onPressed: _clearSearch,
                                icon: const Icon(Icons.close),
                              ),
                            IconButton(
                              tooltip: 'Search',
                              onPressed: _client == null
                                  ? null
                                  : () => _submit(_search.text),
                              icon: const Icon(Icons.arrow_forward),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (sections.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (sections.any((e) => _isRecent(e.subsection)))
                            ChoiceChip(
                              label: const Text('Recently added'),
                              selected:
                                  _query == null &&
                                  _path.isEmpty &&
                                  _showingRecent,
                              onSelected: (_) {
                                _search.clear();
                                _query = null;
                                _format = null;
                                _path.clear();
                                _open(null);
                              },
                            ),
                          for (final entry in sections)
                            if (!_isRecent(entry.subsection))
                              ChoiceChip(
                                label: Text(entry.title),
                                selected:
                                    _query == null &&
                                    _path.isNotEmpty &&
                                    _path.first.$2 == entry.subsection,
                                onSelected: (_) => _browse(
                                  entry.title,
                                  entry.subsection!,
                                  topLevel: true,
                                ),
                              ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        if (_path.isNotEmpty || _query != null)
                          IconButton(
                            onPressed: _back,
                            tooltip: 'Back to previous shelf',
                            icon: const Icon(Icons.arrow_back),
                          ),
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: _client == null
                              ? null
                              : () {
                                  _root = null;
                                  _open(_active);
                                },
                          icon: const Icon(Icons.refresh),
                          tooltip: 'Refresh library',
                        ),
                        IconButton(
                          onPressed: () => setState(() => _grid = !_grid),
                          tooltip: _grid ? 'List view' : 'Cover grid',
                          icon: Icon(
                            _grid
                                ? Icons.view_list_outlined
                                : Icons.grid_view_outlined,
                          ),
                        ),
                      ],
                    ),
                    if (books.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          PopupMenuButton<String>(
                            tooltip: 'Sort books',
                            onSelected: (value) =>
                                setState(() => _sort = value),
                            itemBuilder: (_) => [
                              for (final value in [
                                'Server order',
                                'Title',
                                'Author',
                                'Newest',
                              ])
                                CheckedPopupMenuItem(
                                  value: value,
                                  checked: _sort == value,
                                  child: Text(value),
                                ),
                            ],
                            child: Chip(
                              backgroundColor: _sort != 'Server order'
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.secondaryContainer
                                  : null,
                              avatar: const Icon(Icons.sort, size: 16),
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      _sort,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  const Icon(Icons.arrow_drop_down, size: 18),
                                ],
                              ),
                            ),
                          ),
                          PopupMenuButton<String>(
                            tooltip: 'Filter by format',
                            onSelected: (value) => setState(
                              () => _format = value.isEmpty ? null : value,
                            ),
                            itemBuilder: (_) => [
                              CheckedPopupMenuItem(
                                value: '',
                                checked: _format == null,
                                child: const Text('All formats'),
                              ),
                              for (final format in formats)
                                CheckedPopupMenuItem(
                                  value: format,
                                  checked: _format == format,
                                  child: Text(format),
                                ),
                            ],
                            child: Chip(
                              backgroundColor: _format != null
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.secondaryContainer
                                  : null,
                              avatar: const Icon(Icons.filter_list, size: 16),
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      _format ?? 'All formats',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  const Icon(Icons.arrow_drop_down, size: 18),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Sort and format filter apply to loaded pages.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_loading)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              )
            else if (_error != null)
              SliverToBoxAdapter(
                child: _Empty(
                  icon: Icons.cloud_off_outlined,
                  title: 'Library unavailable',
                  subtitle: _error!,
                  action: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      OutlinedButton(
                        onPressed: () => _open(_active),
                        child: const Text('Try again'),
                      ),
                      TextButton(
                        onPressed: _switching ? null : _setup,
                        child: const Text('Server settings'),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              SliverList.list(
                children: [
                  for (final entry in navigation)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 24,
                      ),
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(entry.title),
                      subtitle: entry.description.isEmpty
                          ? null
                          : Text(entry.description),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _browse(entry.title, entry.subsection!),
                    ),
                ],
              ),
              if (_grid)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 190,
                      mainAxisSpacing: 18,
                      crossAxisSpacing: 14,
                      mainAxisExtent:
                          258.0 +
                          (MediaQuery.textScalerOf(context).scale(14) / 14 -
                                      1.0)
                                  .clamp(0.0, 2.0) *
                              52.0,
                    ),
                    itemCount: visible.length,
                    itemBuilder: (_, index) => _BookTile(
                      book: visible[index],
                      cover: _coverFor(visible[index]),
                      onTap: () => _showBook(visible[index]),
                    ),
                  ),
                )
              else
                SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (_, index) {
                    final book = visible[index];
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 4,
                      ),
                      leading: SizedBox(
                        width: 38,
                        height: 54,
                        child: _Cover(book: book, data: _coverFor(book)),
                      ),
                      title: Text(book.title),
                      subtitle: Text(book.authors.join(', ')),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _showBook(book),
                    );
                  },
                ),
              if (visible.isEmpty && (navigation.isEmpty || books.isNotEmpty))
                SliverToBoxAdapter(child: _emptyCatalog(books.isNotEmpty)),
              if (_feed?.next != null)
                SliverToBoxAdapter(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: OutlinedButton(
                        onPressed: _more ? null : _next,
                        child: Text(_more ? 'Loading…' : 'Load more'),
                      ),
                    ),
                  ),
                ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }

  bool _isRecent(Uri? uri) =>
      uri?.pathSegments.where((part) => part.isNotEmpty).lastOrNull == 'new';

  Widget _emptyCatalog(bool hasBooks) {
    if (hasBooks && _format != null) {
      return _Empty(
        icon: Icons.filter_list_off,
        title: 'No $_format books on the loaded pages',
        subtitle: 'Clear the format filter to show all loaded books.',
        action: OutlinedButton(
          onPressed: () => setState(() => _format = null),
          child: const Text('Clear filter'),
        ),
      );
    }
    if (_query != null) {
      return _Empty(
        icon: Icons.search_off,
        title: 'No search matches',
        subtitle: 'Try another title, author, or keyword.',
        action: OutlinedButton(
          onPressed: _clearSearch,
          child: const Text('Clear search'),
        ),
      );
    }
    if (_path.isNotEmpty) {
      return const _Empty(
        icon: Icons.folder_open,
        title: 'This shelf is empty',
        subtitle: 'Go back or choose another shelf to keep browsing.',
      );
    }
    return const _Empty(
      icon: Icons.auto_stories_outlined,
      title: 'Your library is empty',
      subtitle: 'Add books in Calibre-Web, then refresh the library.',
    );
  }

  Widget _downloadView() => FutureBuilder<List<LocalBook>>(
    future: _downloads,
    builder: (context, snapshot) => Scrollbar(
      controller: _downloadScroll,
      child: ListView(
        controller: _downloadScroll,
        padding: const EdgeInsets.all(22),
        children: [
          const _Masthead(
            title: 'Available offline',
            subtitle: 'YOUR DOWNLOADS',
            icon: Icons.download_done,
          ),
          const SizedBox(height: 18),
          if (snapshot.connectionState != ConnectionState.done)
            const Center(child: CircularProgressIndicator())
          else if (snapshot.hasError)
            _Empty(
              icon: Icons.cloud_off_outlined,
              title: 'Downloads unavailable',
              subtitle: 'Local storage could not be read.',
              action: OutlinedButton(
                onPressed: _reloadDownloads,
                child: const Text('Retry'),
              ),
            )
          else if (snapshot.data!.isEmpty)
            const _Empty(
              icon: Icons.download_for_offline_outlined,
              title: 'Nothing downloaded yet',
              subtitle:
                  'Download a format from any book to keep it here, even when you’re offline.',
            )
          else
            for (final book in snapshot.data!)
              ListTile(
                leading: const Icon(Icons.book_outlined),
                title: Text(book.title),
                subtitle: Text(
                  [
                    book.authors,
                    book.format,
                  ].where((value) => value.isNotEmpty).join(' · '),
                ),
                onTap: ['EPUB', 'PDF'].contains(book.format)
                    ? () => _read(context, book)
                    : () =>
                          _fileAction(context, book, share: !Platform.isLinux),
                trailing: Builder(
                  builder: (buttonContext) => PopupMenuButton<String>(
                    tooltip: 'Download actions',
                    onSelected: (action) async {
                      if (action == 'Remove') {
                        final remove = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('Remove download?'),
                            content: const Text(
                              'This removes the local copy and its reading progress, not the book on your server.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(context, true),
                                child: const Text('Remove'),
                              ),
                            ],
                          ),
                        );
                        if (remove != true || !mounted) return;
                        try {
                          await _offline.remove(book);
                          if (mounted) _reloadDownloads();
                        } catch (error) {
                          if (context.mounted) {
                            _notice(context, _problem(error));
                          }
                        }
                      } else if (buttonContext.mounted) {
                        await _fileAction(
                          buttonContext,
                          book,
                          share: action == _shareLabel,
                        );
                      }
                    },
                    itemBuilder: (_) => [
                      if (!Platform.isLinux)
                        const PopupMenuItem(
                          value: _shareLabel,
                          child: Text(_shareLabel),
                        ),
                      if (!Platform.isIOS)
                        const PopupMenuItem(
                          value: _exportLabel,
                          child: Text(_exportLabel),
                        ),
                      const PopupMenuItem(
                        value: 'Remove',
                        child: Text('Remove download'),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    ),
  );
}

Future<void> _saveSettings(ServerSettings settings) async {
  try {
    await _settings.write(settings);
  } catch (_) {
    throw const CalibreException(
      'Could not save credentials. Unlock or enable your system keychain and try again.',
    );
  }
}

class _Setup extends StatefulWidget {
  const _Setup({this.initial, required this.createClient});
  final ServerSettings? initial;
  final CalibreClient Function(ServerSettings) createClient;

  @override
  State<_Setup> createState() => _SetupState();
}

class _SetupState extends State<_Setup> {
  late final _lan = TextEditingController(
    text: widget.initial?.lan.toString() ?? 'http://192.168.6.150:8083',
  );
  late final _tailscale = TextEditingController(
    text: widget.initial?.tailscale?.toString(),
  );
  late var _route = widget.initial?.route ?? ServerRoute.lan;
  late final _user = TextEditingController(text: widget.initial?.username);
  late final _password = TextEditingController(text: widget.initial?.password);
  bool _busy = false;
  bool _hide = true;
  String? _error;

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    CalibreClient? client;
    try {
      if (_route == ServerRoute.tailscale && _tailscale.text.trim().isEmpty) {
        throw const FormatException(
          'Enter a Tailscale server URL or connect over LAN.',
        );
      }
      final settings = ServerSettings(
        _lan.text,
        _user.text.trim(),
        _password.text,
        tailscaleUrl: _tailscale.text,
        route: _route,
      ).keepingLibraryOf(widget.initial);
      client = widget.createClient(settings);
      final root = await client.feed(client.catalog);
      if (!mounted) return;
      await _saveSettings(settings);
      TextInput.finishAutofillContext(shouldSave: true);
      if (!mounted) return;
      Navigator.pop(context, (client, root));
      client = null;
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _problem(error);
          _busy = false;
        });
      }
    } finally {
      client?.close();
    }
  }

  @override
  void dispose() {
    _lan.dispose();
    _tailscale.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (!_busy) Navigator.maybePop(context);
      },
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        appBar: AppBar(title: const Text('Server settings')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 550),
              child: Scrollbar(
                child: AutofillGroup(
                  onDisposeAction: AutofillContextAction.cancel,
                  child: ListView(
                    padding: const EdgeInsets.all(22),
                    children: [
                      const _Masthead(
                        title: 'Connect your library',
                        subtitle: 'CALIBRE-WEB',
                        icon: Icons.link,
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'Save the home network address and, optionally, a Tailscale address for the same Calibre-Web library. Both use the same login; leave it blank if the server allows anonymous access.',
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: _lan,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.url],
                        decoration: const InputDecoration(
                          labelText: 'LAN server URL',
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _tailscale,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.url],
                        decoration: const InputDecoration(
                          labelText: 'Tailscale server URL (optional)',
                          hintText: 'http://your-server.tailnet.ts.net:8083',
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Connect using',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SegmentedButton<ServerRoute>(
                          segments: [
                            for (final route in ServerRoute.values)
                              ButtonSegment(
                                value: route,
                                label: Text(route.label),
                              ),
                          ],
                          selected: {_route},
                          onSelectionChanged: _busy
                              ? null
                              : (routes) =>
                                    setState(() => _route = routes.single),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _user,
                        enabled: !_busy,
                        autocorrect: false,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.username],
                        decoration: const InputDecoration(
                          labelText: 'Username',
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _password,
                        enabled: !_busy,
                        obscureText: _hide,
                        textInputAction: TextInputAction.done,
                        autofillHints: const [AutofillHints.password],
                        onSubmitted: (_) => _save(),
                        decoration: InputDecoration(
                          labelText: 'Password',
                          suffixIcon: IconButton(
                            tooltip: _hide ? 'Show password' : 'Hide password',
                            onPressed: () => setState(() => _hide = !_hide),
                            icon: Icon(
                              _hide
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Use HTTP only on a trusted network. When available, prefer HTTPS. Credentials are saved in your system’s secure storage.',
                      ),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: _busy ? null : _save,
                        icon: _busy
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.check),
                        label: Text(_busy ? 'Connecting…' : 'Connect and save'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class BookDetail extends StatefulWidget {
  const BookDetail({
    super.key,
    required this.client,
    required this.book,
    this.cover,
  });
  final CalibreClient client;
  final CatalogEntry book;
  final Future<Uint8List>? cover;
  @override
  State<BookDetail> createState() => _DetailState();
}

class _DetailState extends State<BookDetail> {
  final _saved = <String, LocalBook>{};
  late BookFormat? _selected =
      widget.book.formats
          .where((format) => format.name == 'EPUB')
          .firstOrNull ??
      widget.book.formats.firstOrNull;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _restoreDownloads();
  }

  Future<void> _restoreDownloads() async {
    for (final format in widget.book.formats) {
      try {
        final book = await _offline.find(widget.client, widget.book, format);
        if (!mounted) return;
        if (book != null) setState(() => _saved[format.name] = book);
      } on FileSystemException {
        return;
      }
    }
  }

  Future<void> _act(
    BuildContext buttonContext,
    BookFormat format,
    String action,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (action == 'send') {
        final message = await widget.client.sendToReader(format);
        if (mounted) _notice(context, message);
        return;
      }
      if (action == 'convert') {
        await _convertAndSend(format);
        return;
      }
      final book =
          _saved[format.name] ??
          await _offline.download(widget.client, widget.book, format);
      if (!mounted) return;
      setState(() => _saved[format.name] = book);
      if (action == 'read') {
        await _read(context, book);
      } else if ((action == 'share' || action == 'save') &&
          buttonContext.mounted) {
        await _fileAction(buttonContext, book, share: action == 'share');
      } else if (action == 'download') {
        _notice(context, 'Saved for offline reading');
      }
    } catch (error) {
      if (mounted) _notice(context, _problem(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _convertAndSend(BookFormat format) async {
    final options = (await widget.client.sendOptions(
      format,
    )).where((option) => option.convert > 0 && option.matches(format)).toList();
    if (!mounted) return;
    if (options.isEmpty) {
      _notice(
        context,
        'Calibre-Web does not offer conversion for ${format.name}. Choose another format or download a copy.',
      );
      return;
    }
    final selected = await showDialog<SendOption>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Convert and send to Kindle / e-reader'),
        children: [
          for (final option in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, option),
              child: Text(option.label),
            ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    final message = await widget.client.sendToReader(
      format,
      convert: selected.convert,
    );
    if (mounted) _notice(context, message);
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          Navigator.maybePop(context),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () =>
          Navigator.maybePop(context),
      const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): () =>
          Navigator.maybePop(context),
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        appBar: AppBar(title: const Text('Book details')),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 600;
              final coverWidth = wide ? 136.0 : 96.0;
              final coverHeight = wide ? 196.0 : 138.0;
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 850),
                  child: Scrollbar(
                    child: ListView(
                      padding: const EdgeInsets.all(22),
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: coverWidth,
                              height: coverHeight,
                              child: _Cover(
                                book: widget.book,
                                data: widget.cover,
                              ),
                            ),
                            const SizedBox(width: 18),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Semantics(
                                    header: true,
                                    child: Text(
                                      widget.book.title,
                                      style:
                                          (wide
                                                  ? Theme.of(
                                                      context,
                                                    ).textTheme.headlineMedium
                                                  : Theme.of(
                                                      context,
                                                    ).textTheme.headlineSmall)
                                              ?.copyWith(
                                                fontWeight: FontWeight.w800,
                                              ),
                                    ),
                                  ),
                                  if (widget.book.authors.isNotEmpty)
                                    Text(
                                      widget.book.authors.join(', '),
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      for (final tag in widget.book.tags)
                                        Chip(label: Text(tag)),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (widget.book.description.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          Semantics(
                            header: true,
                            child: Text(
                              'About this book',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SelectionArea(
                            child: Text(
                              widget.book.description,
                              style: const TextStyle(height: 1.45),
                            ),
                          ),
                        ],
                        const SizedBox(height: 22),
                        Semantics(
                          header: true,
                          child: Text(
                            'Formats & devices',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (_selected case final format?) ...[
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final choice in widget.book.formats)
                                ChoiceChip(
                                  label: Text(choice.name),
                                  selected: choice == format,
                                  avatar: _saved.containsKey(choice.name)
                                      ? const Icon(
                                          Icons.download_done,
                                          semanticLabel: 'Saved offline',
                                        )
                                      : null,
                                  onSelected: _busy
                                      ? null
                                      : (_) =>
                                            setState(() => _selected = choice),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          _formatCard(format),
                        ] else
                          const Text('No ebook formats are available.'),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _formatCard(BookFormat format) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _saved.containsKey(format.name)
                ? '${format.name} · Saved offline'
                : format.name,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: LinearProgressIndicator(),
            )
          else
            const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (format.readable)
                FilledButton.icon(
                  onPressed: !_busy
                      ? () => _act(context, format, 'read')
                      : null,
                  icon: const Icon(Icons.auto_stories_outlined),
                  label: const Text('Read'),
                ),
              if (!_saved.containsKey(format.name))
                OutlinedButton.icon(
                  onPressed: !_busy
                      ? () => _act(context, format, 'download')
                      : null,
                  icon: const Icon(Icons.download),
                  label: const Text('Download'),
                ),
              if (format.sendable)
                OutlinedButton.icon(
                  onPressed: !_busy
                      ? () => _act(context, format, 'send')
                      : null,
                  icon: const Icon(Icons.send_outlined),
                  label: const Text('Send to Kindle / e-reader'),
                ),
              if (!format.sendable && ['MOBI', 'AZW3'].contains(format.name))
                OutlinedButton.icon(
                  onPressed: !_busy
                      ? () => _act(context, format, 'convert')
                      : null,
                  icon: const Icon(Icons.send_outlined),
                  label: const Text('Check Kindle conversion…'),
                ),
              if (!Platform.isLinux)
                Builder(
                  builder: (context) => OutlinedButton.icon(
                    onPressed: !_busy
                        ? () => _act(context, format, 'share')
                        : null,
                    icon: const Icon(Icons.ios_share),
                    label: const Text(_shareLabel),
                  ),
                ),
              if (!Platform.isIOS)
                OutlinedButton.icon(
                  onPressed: !_busy
                      ? () => _act(context, format, 'save')
                      : null,
                  icon: const Icon(Icons.save_alt),
                  label: const Text(_exportLabel),
                ),
            ],
          ),
          if (format.sendable || ['MOBI', 'AZW3'].contains(format.name)) ...[
            const SizedBox(height: 8),
            Text(
              'Calibre-Web queues delivery to your configured e-reader email. Queueing does not confirm delivery.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    ),
  );
}

Future<void> _read(BuildContext context, LocalBook book) =>
    Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => BookReader(book: book)),
    );

Future<void> _fileAction(
  BuildContext context,
  LocalBook book, {
  required bool share,
}) async {
  try {
    if (share) {
      final box = context.findRenderObject() as RenderBox?;
      final origin = box != null && box.hasSize && !box.size.isEmpty
          ? box.localToGlobal(Offset.zero) & box.size
          : const Rect.fromLTWH(1, 1, 1, 1);
      final copy = await book.prepareShareCopy();
      try {
        if (!context.mounted) return;
        final result = await SharePlus.instance.share(
          ShareParams(
            files: [
              XFile(copy.path, mimeType: book.mime.isEmpty ? null : book.mime),
            ],
            sharePositionOrigin: origin,
          ),
        );
        if (result.status == ShareResultStatus.unavailable && context.mounted) {
          _notice(context, 'Sharing is unavailable on this device.');
        }
      } on UnimplementedError {
        if (context.mounted) {
          _notice(context, 'Sharing is unavailable on this device.');
        }
      }
    } else {
      final target = await getSaveLocation(suggestedName: book.filename);
      if (target == null || target.path == book.file.path) return;
      await book.file.copy(target.path);
      if (context.mounted) {
        _notice(context, 'Saved "${paths.basename(target.path)}"');
      }
    }
  } on FileSystemException {
    if (context.mounted) {
      _notice(
        context,
        share
            ? 'Could not prepare the book for sharing on this device.'
            : 'Could not save a copy to that location. Choose another folder and try again.',
      );
    }
  } on PlatformException {
    if (context.mounted) {
      _notice(
        context,
        share
            ? 'Could not open the share sheet on this device.'
            : 'Could not open the save dialog on this device.',
      );
    }
  }
}

class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.title,
    required this.subtitle,
    required this.icon,
  });
  final String title;
  final String subtitle;
  final IconData icon;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 460;
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(compact ? 16 : 20),
          gradient: const LinearGradient(colors: [_green, Color(0xff143931)]),
        ),
        child: Padding(
          padding: EdgeInsets.all(compact ? 16 : 24),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: Color(0xffc4ddd0),
                        letterSpacing: 2,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: compact ? 4 : 8),
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: compact ? 22 : 30,
                          height: 1.15,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'serif',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              ExcludeSemantics(
                child: Icon(
                  icon,
                  size: compact ? 34 : 44,
                  color: const Color(0xffdece99),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _Empty extends StatelessWidget {
  const _Empty({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: _green),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 6),
            Text(subtitle, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    ),
  );
}

class _BookTile extends StatelessWidget {
  const _BookTile({required this.book, this.cover, required this.onTap});
  final CatalogEntry book;
  final Future<Uint8List>? cover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final authors = book.authors.join(', ');
    final label = authors.isEmpty ? book.title : '${book.title} by $authors';
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ExcludeSemantics(
                  child: _Cover(book: book, data: cover),
                ),
              ),
              const SizedBox(height: 7),
              ExcludeSemantics(
                child: Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              ExcludeSemantics(
                child: Text(
                  authors,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.book, this.data});
  final CatalogEntry book;
  final Future<Uint8List>? data;

  @override
  Widget build(BuildContext context) {
    const shades = [
      Color(0xff376458),
      Color(0xff85543b),
      Color(0xff425b78),
      Color(0xff736248),
    ];
    final shade =
        shades[book.title.codeUnits.fold<int>(0, (sum, value) => sum + value) %
            shades.length];
    Widget placeholder() => Container(
      color: shade,
      alignment: Alignment.center,
      child: const Icon(Icons.menu_book_rounded, color: Color(0xfff4e0b3)),
    );
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox.expand(
          child: FutureBuilder<Uint8List>(
            future: data,
            builder: (context, snapshot) => snapshot.hasData
                ? Image.memory(
                    snapshot.data!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => placeholder(),
                  )
                : placeholder(),
          ),
        ),
      ),
    );
  }
}
