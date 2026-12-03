import 'dart:convert';
import 'dart:io';

import 'package:bookmunity/core/db/app_database.dart';
import 'package:bookmunity/design/brutal_theme.dart';
import 'package:bookmunity/features/discover/data/discover_http.dart';
import 'package:bookmunity/features/discover/data/discover_models.dart';
import 'package:bookmunity/features/discover/data/discover_providers.dart';
import 'package:bookmunity/features/discover/data/discover_repository.dart';
import 'package:bookmunity/features/discover/data/gutenberg_catalog.dart';
import 'package:bookmunity/features/discover/data/gutenberg_index.dart';
import 'package:bookmunity/features/discover/data/modern_books_catalog.dart';
import 'package:bookmunity/features/discover/data/open_library_catalog.dart';
import 'package:bookmunity/features/discover/data/standard_ebooks_catalog.dart';
import 'package:bookmunity/features/discover/presentation/discover_book_screen.dart';
import 'package:bookmunity/features/discover/presentation/discover_screen.dart';
import 'package:bookmunity/providers/app_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String _fixture(String name) =>
    File('test/fixtures/discover/$name').readAsStringSync();

http.Response _ok(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: {'content-type': 'text/plain; charset=utf-8'},
);

/// Serves the saved real responses; anything else fails like a dead host.
MockClient _fixtureClient({bool offline = false}) => MockClient((
  request,
) async {
  if (offline) {
    throw http.ClientException('Failed host lookup: ${request.url.host}');
  }
  final url = request.url;
  if (url.host == 'standardebooks.org') {
    if (url.path == '/ebooks') {
      return _ok(_fixture('standard_ebooks_popular.html'));
    }
    if (url.path.startsWith('/subjects/')) {
      return _ok(_fixture('standard_ebooks_subject_horror.html'));
    }
    if (url.path == '/feeds/atom/all') {
      return _ok(_fixture('standard_ebooks_search_dracula.xml'));
    }
    if (url.path == '/feeds/atom/new-releases') {
      return _ok(_fixture('standard_ebooks_new_releases.xml'));
    }
  }
  if (url.host == 'openlibrary.org' && url.path == '/search.json') {
    // The free source filters on ebook_access; modern books do not.
    return _ok(
      url.queryParameters['q']!.contains('ebook_access')
          ? _fixture('open_library_search_dracula.json')
          : _fixture('open_library_modern_search_harari.json'),
    );
  }
  if (url.host == 'openlibrary.org' && url.path == '/trending/weekly.json') {
    return _ok(_fixture('open_library_trending_weekly.json'));
  }
  if (url.host == 'openlibrary.org' && url.path.startsWith('/works/')) {
    return _ok(_fixture('open_library_work_atomic_habits.json'));
  }
  return http.Response('not found', 404);
});

Widget _app(
  Widget home, {
  required MockClient client,
  ThemeMode mode = ThemeMode.light,
  List<Book> books = const [],
  AppDatabase? database,
}) {
  final discoverHttp = DiscoverHttp(client: client);
  return ProviderScope(
    overrides: [
      discoverHttpProvider.overrideWithValue(discoverHttp),
      discoverRepositoryProvider.overrideWithValue(
        DiscoverRepository([
          StandardEbooksCatalog(discoverHttp),
          GutenbergCatalog(
            discoverHttp,
            index: () async => GutenbergIndex.fromJson(
              jsonDecode(_fixture('gutenberg_catalog_sample.json'))
                  as Map<String, dynamic>,
            ),
          ),
          OpenLibraryCatalog(discoverHttp),
          ModernBooksCatalog(discoverHttp),
        ]),
      ),
      if (database != null)
        databaseProvider.overrideWith((ref) => database)
      else
        booksProvider.overrideWith((ref) => Stream.value(books)),
    ],
    child: MaterialApp(
      theme: brutalTheme(dark: false),
      darkTheme: brutalTheme(dark: true),
      themeMode: mode,
      home: home,
    ),
  );
}

void _phoneSize(WidgetTester tester, {double width = 320}) {
  tester.view.physicalSize = Size(width * 2, 640 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('browses Standard Ebooks at 320 dp in light and dark', (
    tester,
  ) async {
    _phoneSize(tester);
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      await tester.pumpWidget(
        _app(const DiscoverScreen(), client: _fixtureClient(), mode: mode),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Frankenstein'), findsWidgets);
      expect(find.text('Mary Shelley'), findsOneWidget);
      expect(find.text('Popular'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Load more'),
        300,
        scrollable: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      expect(find.text('Load more'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('browses trending modern books', (tester) async {
    _phoneSize(tester);
    await tester.pumpWidget(
      _app(const DiscoverScreen(), client: _fixtureClient()),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.ensureVisible(find.text('Modern books'));
    await tester.pump();
    await tester.tap(find.text('Modern books'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Trending'), findsOneWidget);
    expect(find.text('Atomic Habits'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search lists modern books after the free ones', (tester) async {
    _phoneSize(tester, width: 400);
    await tester.pumpWidget(
      _app(const DiscoverScreen(), client: _fixtureClient()),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(TextField), 'dracula');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.scrollUntilVisible(
      find.text('Modern books'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('Modern books'), findsOneWidget);
    expect(find.textContaining('import your own copy'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a modern book can be shelved without a file', (tester) async {
    _phoneSize(tester);
    final database = AppDatabase(NativeDatabase.memory());
    final sapiens = ModernBooksCatalog.parseDocs(
      (jsonDecode(_fixture('open_library_modern_search_harari.json'))
          as Map)['docs'],
    ).books.first;
    await tester.pumpWidget(
      _app(
        DiscoverBookScreen(book: sapiens),
        client: _fixtureClient(),
        database: database,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Not free to download'), findsOneWidget);
    expect(find.text('Borrow at Open Library'), findsOneWidget);
    expect(find.text('Amazon'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.text('Add to Want to Read'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump(const Duration(milliseconds: 100));
    // The database answers in real time, not in the test's fake time.
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
    final book = (await tester.runAsync(database.getBooks))!.single;
    expect(book.title, 'Sapiens');
    expect(book.author, 'Yuval Noah Harari');
    expect(book.bookKey, 'sapiens|yuval-noah-harari');
    expect(book.shelf, 'wantToRead');
    expect(book.filePath, isNull);
    expect(book.coverUrl, sapiens.coverUrl);
    expect(find.text('On your Want to Read shelf'), findsOneWidget);
    expect(find.text('Import your copy'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    // Lets the library stream finish closing. The in-memory database is
    // left open: closing it from fake time never completes.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('switches source and shelf', (tester) async {
    _phoneSize(tester);
    await tester.pumpWidget(
      _app(const DiscoverScreen(), client: _fixtureClient()),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Project Gutenberg'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Pride and Prejudice'), findsWidgets);
    expect(find.text('Jane Austen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('searches every library and merges duplicates', (tester) async {
    _phoneSize(tester);
    await tester.pumpWidget(
      _app(const DiscoverScreen(), client: _fixtureClient()),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(TextField), 'dracula');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Free books for “dracula”'), findsOneWidget);
    // Standard Ebooks, Gutenberg and Open Library all have "Dracula" by
    // Bram Stoker: it is shown as one card. Each card shows its title twice
    // while covers load (placeholder and caption).
    expect(find.text('Dracula'), findsNWidgets(2));
    expect(find.text("Dracula's Guest"), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows an offline state with a retry', (tester) async {
    _phoneSize(tester);
    await tester.pumpWidget(
      _app(const DiscoverScreen(), client: _fixtureClient(offline: true)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('You are offline'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('book details show size, download and in-library state', (
    tester,
  ) async {
    _phoneSize(tester);
    const book = DiscoverBook(
      source: DiscoverSource.standardEbooks,
      id: '/ebooks/bram-stoker/dracula',
      title: 'Dracula',
      authors: ['Bram Stoker'],
      description: 'An ancient undead monster terrorizes Victorian London.',
      subjects: ['Horror'],
      download: DownloadOption(
        urls: ['https://standardebooks.org/x.epub?source=download'],
        format: BookFormat.epub,
        sizeBytes: 633867,
      ),
    );
    await tester.pumpWidget(
      _app(const DiscoverBookScreen(book: book), client: _fixtureClient()),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Download EPUB · 620 KB'), findsOneWidget);
    expect(find.text('About this book'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final owned = Book(
      id: 9,
      title: 'Dracula',
      author: 'Bram Stoker',
      filePath: '/books/dracula.epub',
      fileHash: 'h',
      bookKey: 'dracula|bram-stoker',
      shelf: 'wantToRead',
      addedAt: DateTime(2026),
      progressPercent: 0,
      isFinished: false,
      changedAt: 0,
      stateChangedAt: 0,
      dirty: false,
      deleted: false,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      _app(
        const DiscoverBookScreen(book: book),
        client: _fixtureClient(),
        books: [owned],
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('In your library'), findsOneWidget);
    expect(find.text('Read now'), findsOneWidget);
  });
}
