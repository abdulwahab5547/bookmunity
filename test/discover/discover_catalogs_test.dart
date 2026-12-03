import 'dart:convert';
import 'dart:io';

import 'package:bookmunity/features/discover/data/discover_http.dart';
import 'package:bookmunity/features/discover/data/discover_models.dart';
import 'package:bookmunity/features/discover/data/discover_repository.dart';
import 'package:bookmunity/features/discover/data/gutenberg_catalog.dart';
import 'package:bookmunity/features/discover/data/gutenberg_index.dart';
import 'package:bookmunity/features/discover/data/modern_books_catalog.dart';
import 'package:bookmunity/features/discover/data/open_library_catalog.dart';
import 'package:bookmunity/features/discover/data/standard_ebooks_catalog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Trimmed real responses, saved on 2026-11-23.
String fixture(String name) =>
    File('test/fixtures/discover/$name').readAsStringSync();

http.Response utf8Response(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: {'content-type': 'text/plain; charset=utf-8'},
);

Map<String, dynamic> jsonFixture(String name) =>
    jsonDecode(fixture(name)) as Map<String, dynamic>;

void main() {
  group('Gutenberg (bundled catalogue)', () {
    GutenbergCatalog catalog({http.Client? client}) => GutenbergCatalog(
      DiscoverHttp(
        client: client ?? MockClient((_) async => http.Response('', 404)),
      ),
      index: () async =>
          GutenbergIndex.fromJson(jsonFixture('gutenberg_catalog_sample.json')),
    );

    test(
      'lists the most downloaded books with EPUB links and covers',
      () async {
        final page = await catalog().browse(GutenbergCatalog.popular);
        expect(page.books, hasLength(GutenbergCatalog.pageSize));
        expect(page.hasMore, isTrue);
        final pride = page.books.first;
        expect(pride.id, '1342');
        expect(pride.title, 'Pride and Prejudice');
        expect(pride.authors, ['Jane Austen']);
        expect(
          pride.coverUrl,
          'https://gutenberg.pglaf.org/cache/epub/1342/pg1342.cover.medium.jpg',
        );
        expect(pride.download!.urls, [
          'https://www.gutenberg.org/ebooks/1342.epub3.images',
          'https://gutenberg.pglaf.org/cache/epub/1342/pg1342-images-3.epub',
        ]);
        expect(pride.popularity, greaterThan(1000));
        final more = await catalog().browse(GutenbergCatalog.popular, page: 2);
        expect(more.books.first.id, isNot(pride.id));
      },
    );

    test('searches titles and authors on the phone, no request', () async {
      var requests = 0;
      final page = await catalog(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 503);
        }),
      ).search('DRACULA stoker');
      expect(page.books.first.title, 'Dracula');
      expect(page.books.first.authors, ['Bram Stoker']);
      expect(page.books.map((book) => book.title), contains("Dracula's Guest"));
      expect(requests, 0);
      expect((await catalog().search('austen pride')).books.single.id, '1342');
      expect((await catalog().search('   ')).books, isEmpty);
    });

    test('topic and newest shelves', () async {
      final romance = await catalog().browse(
        const DiscoverShelf('topic:love stories', 'Romance'),
      );
      expect(
        romance.books.map((book) => book.title),
        contains('Pride and Prejudice'),
      );
      final newest = await catalog().browse(GutenbergCatalog.newest);
      final ids = [for (final book in newest.books) int.parse(book.id)];
      expect(ids, orderedEquals([...ids]..sort((a, b) => b.compareTo(a))));
    });

    test('details read the summary and subjects from the RDF record', () async {
      final asked = <String>[];
      final dracula = (await catalog().search('dracula stoker')).books.first;
      final book = await catalog(
        client: MockClient((request) async {
          asked.add(request.url.host);
          // gutenberg.org is down: the mirror answers.
          if (request.url.host == 'www.gutenberg.org') {
            return http.Response('maintenance', 503);
          }
          if (request.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '1234'});
          }
          return utf8Response(fixture('gutenberg_pg345.rdf'));
        }),
      ).details(dracula);
      expect(asked.take(2), ['www.gutenberg.org', 'gutenberg.pglaf.org']);
      expect(book.description, startsWith('"Dracula" by Bram Stoker'));
      expect(book.description, isNot(contains('automatically generated')));
      expect(book.subjects, contains('Vampires'));
      expect(book.download!.sizeBytes, 1234);
    });

    test('the real bundled catalogue decodes and searches fast', () {
      final watch = Stopwatch()..start();
      final index = GutenbergIndex.decode(
        File(GutenbergIndex.asset).readAsBytesSync(),
      );
      final decoded = watch.elapsedMilliseconds;
      expect(index.entries.length, greaterThan(70000));
      expect(index.entries.first.title, isNotEmpty);
      watch.reset();
      final results = index.search('sherlock holmes');
      expect(results.first.authors, contains('Arthur Conan Doyle'));
      expect(watch.elapsedMilliseconds, lessThan(500));
      // Printed for reference; decoding runs in a background isolate.
      debugPrint('decode ${decoded}ms, search ${watch.elapsedMilliseconds}ms');
    });

    test('the bundled catalogue decodes', () {
      final index = GutenbergIndex.fromJson(
        jsonFixture('gutenberg_catalog_sample.json'),
      );
      expect(index.topics, contains('detective'));
      expect(
        index.entries.first.downloads,
        greaterThan(index.entries.last.downloads),
      );
      expect(GutenbergIndex.normalize('Les Misérables'), 'les miserables');
    });
  });

  group('Standard Ebooks', () {
    test('parses the public new-releases Atom feed', () {
      final page = StandardEbooksCatalog.parseAtom(
        fixture('standard_ebooks_new_releases.xml'),
      );
      expect(page.books, hasLength(2));
      final book = page.books.first;
      expect(book.title, 'Confessions of Zeno');
      expect(book.authors, ['Italo Svevo']);
      expect(book.summary, 'To quit smoking, a man writes his memoirs.');
      expect(book.description, contains('Zeno Cosini'));
      expect(book.description, isNot(contains('<p>')));
      expect(book.download!.primaryUrl, endsWith('.epub?source=download'));
      expect(book.download!.sizeBytes, greaterThan(100000));
      expect(book.coverUrl, startsWith('https://standardebooks.org/'));
      expect(book.subjects.first, 'Fiction');
    });

    test('parses Atom search results and their total', () {
      final page = StandardEbooksCatalog.parseAtom(
        fixture('standard_ebooks_search_dracula.xml'),
      );
      expect(page.total, 1);
      expect(page.hasMore, isFalse);
      final dracula = page.books.single;
      expect(dracula.id, '/ebooks/bram-stoker/dracula');
      expect(
        dracula.download!.primaryUrl,
        'https://standardebooks.org/ebooks/bram-stoker/dracula/downloads/'
        'bram-stoker_dracula.epub?source=download',
      );
      expect(dracula.download!.sizeBytes, 633867);
    });

    test('parses catalogue pages through their schema.org markup', () {
      final page = StandardEbooksCatalog.parseCatalogue(
        fixture('standard_ebooks_popular.html'),
      );
      expect(page.books.map((b) => b.title), [
        'Frankenstein',
        'Pride and Prejudice',
        'Meditations',
      ]);
      expect(page.hasMore, isTrue);
      final frankenstein = page.books.first;
      expect(frankenstein.authors, ['Mary Shelley']);
      expect(
        frankenstein.coverUrl,
        startsWith('https://standardebooks.org/images/covers/'),
      );
      expect(frankenstein.subjects, containsAll(['Horror', 'Science Fiction']));
      // Translations have a third path segment.
      expect(
        page.books.last.download!.primaryUrl,
        'https://standardebooks.org/ebooks/marcus-aurelius/meditations/'
        'george-long/downloads/marcus-aurelius_meditations_george-long.epub'
        '?source=download',
      );
    });

    test('parses subject pages, whose author markup differs', () {
      final page = StandardEbooksCatalog.parseCatalogue(
        fixture('standard_ebooks_subject_horror.html'),
      );
      expect(page.books, hasLength(3));
      expect(page.books.first.title, 'Frankenstein');
      expect(page.books.first.authors, ['Mary Shelley']);
      expect(page.books[1].title, 'Dracula');
    });
  });

  group('Open Library', () {
    test('keeps only public works and remembers their archive items', () {
      final page = OpenLibraryCatalog.parseSearch(
        jsonFixture('open_library_search_dracula.json'),
      );
      expect(page.books, isNotEmpty);
      final dracula = page.books.first;
      expect(dracula.id, '/works/OL85892W');
      expect(dracula.archiveIds.first, 'dracula00stok_8');
      expect(
        dracula.coverUrl,
        'https://covers.openlibrary.org/b/id/12216503-M.jpg',
      );
      expect(dracula.download, isNull, reason: 'resolved in details');
    });

    test('drops borrow-only works', () {
      final page = OpenLibraryCatalog.parseSearch({
        'numFound': 1,
        'docs': [
          {
            'key': '/works/OL1W',
            'title': 'Lent book',
            'ebook_access': 'borrowable',
            'ia': ['lent0000'],
          },
        ],
      });
      expect(page.books, isEmpty);
    });

    test('offers the EPUB of an unrestricted archive item', () {
      final option = OpenLibraryCatalog.pickArchiveFile(
        'dracula00stok_8',
        jsonFixture('archive_public_item.json'),
      );
      expect(option!.format, BookFormat.epub);
      expect(
        option.primaryUrl,
        'https://archive.org/download/dracula00stok_8/dracula00stok_8.epub',
      );
      expect(option.sizeBytes, 6206808);
    });

    test('refuses lending-only archive items', () {
      expect(
        OpenLibraryCatalog.pickArchiveFile(
          'bwb_KU-314-467',
          jsonFixture('archive_restricted_item.json'),
        ),
        isNull,
      );
    });

    test('falls back to a text PDF when there is no EPUB', () {
      final option = OpenLibraryCatalog.pickArchiveFile('scan01', {
        'metadata': {'mediatype': 'texts'},
        'files': [
          {'name': 'scan01_encrypted.pdf', 'format': 'ACS Encrypted PDF'},
          {'name': 'scan01.pdf', 'format': 'Text PDF', 'size': '5000000'},
        ],
      });
      expect(option!.format, BookFormat.pdf);
      expect(option.primaryUrl, endsWith('/scan01/scan01.pdf'));
    });

    test('cleans user input before it reaches the Solr query', () {
      expect(
        OpenLibraryCatalog.sanitizeQuery('dracula) OR (title:*"x'),
        'dracula title x',
      );
    });
  });

  group('unified search', () {
    DiscoverBook book(DiscoverSource source, String title, String author) =>
        DiscoverBook(
          source: source,
          id: '$source/$title',
          title: title,
          authors: [author],
        );

    test('folds the same book from several sources into one entry', () {
      final merged = DiscoverRepository.merge({
        DiscoverSource.gutenberg: [
          book(DiscoverSource.gutenberg, 'Dracula', 'Bram Stoker'),
          book(DiscoverSource.gutenberg, "Dracula's Guest", 'Bram Stoker'),
        ],
        DiscoverSource.openLibrary: [
          book(DiscoverSource.openLibrary, 'Dracula', 'Bram Stoker'),
        ],
        DiscoverSource.standardEbooks: [
          book(DiscoverSource.standardEbooks, 'Dracula', 'Bram Stoker'),
        ],
      });
      expect(merged, hasLength(2));
      expect(merged.first.source, DiscoverSource.standardEbooks);
      expect(merged.first.alsoFrom.map((b) => b.source), [
        DiscoverSource.gutenberg,
        DiscoverSource.openLibrary,
      ]);
      expect(merged[1].title, "Dracula's Guest");
    });

    test('ignores subtitles and leading articles when matching', () {
      expect(
        dedupeTitle('Frankenstein; Or, The Modern Prometheus'),
        dedupeTitle('Frankenstein'),
      );
      expect(dedupeTitle('The Time Machine'), dedupeTitle('Time machine'));
      expect(dedupeAuthor(['Mary Wollstonecraft Shelley']), 'shelley');
    });

    test('reports failed sources and keeps the others', () async {
      final repository = DiscoverRepository([
        GutenbergCatalog(
          DiscoverHttp(
            client: MockClient((_) async => http.Response('down', 503)),
          ),
          index: () async => throw StateError('asset missing'),
        ),
        StandardEbooksCatalog(
          DiscoverHttp(
            client: MockClient(
              (_) async =>
                  utf8Response(fixture('standard_ebooks_search_dracula.xml')),
            ),
          ),
        ),
        OpenLibraryCatalog(
          DiscoverHttp(
            client: MockClient(
              (_) async => throw http.ClientException(
                'Failed host lookup: openlibrary.org',
              ),
            ),
          ),
        ),
      ]);
      final result = await repository.searchAll('dracula');
      expect(result.books.single.title, 'Dracula');
      expect(result.errors.keys, {
        DiscoverSource.gutenberg,
        DiscoverSource.openLibrary,
      });
      expect(
        result.errors[DiscoverSource.gutenberg],
        isA<DiscoverSourceException>(),
      );
      expect(
        result.errors[DiscoverSource.openLibrary],
        isA<DiscoverOfflineException>(),
      );
      expect(result.offline, isFalse);
    });
  });

  group('Modern books (Open Library)', () {
    test('lists copyrighted books with covers and lending links', () {
      final page = ModernBooksCatalog.parseDocs(
        jsonFixture('open_library_modern_search_harari.json')['docs'],
      );
      final sapiens = page.books.first;
      expect(sapiens.source, DiscoverSource.modern);
      expect(sapiens.title, 'Sapiens');
      expect(sapiens.authors, ['Yuval Noah Harari']);
      expect(sapiens.coverUrl, startsWith('https://covers.openlibrary.org/'));
      expect(sapiens.download, isNull);
      expect(sapiens.borrowable, isTrue);
      expect(sapiens.pageUrl, startsWith('https://openlibrary.org/works/'));
      expect(
        page.books.map((book) => book.title),
        contains('21 Lessons for the 21st Century'),
      );
      final links = ModernBooksCatalog.storeLinks(sapiens);
      expect(links.map((link) => link.label), [
        'Google Play Books',
        'Amazon',
        'Borrow at Open Library',
      ]);
      expect(links.first.url.queryParameters['q'], 'Sapiens Yuval Noah Harari');
    });

    test('leaves free scans to the Open Library source', () {
      final page = ModernBooksCatalog.parseDocs([
        {'key': '/works/OL1W', 'title': 'Dracula', 'ebook_access': 'public'},
        {'key': '/works/OL2W', 'title': 'Nexus', 'ebook_access': 'no_ebook'},
        {'key': '/books/OL3M', 'title': 'An edition, not a work'},
      ]);
      expect(page.books.map((book) => book.title), ['Nexus']);
    });

    test('browses weekly trending books', () async {
      final catalog = ModernBooksCatalog(
        DiscoverHttp(
          client: MockClient((request) async {
            expect(request.url.path, '/trending/weekly.json');
            return utf8Response(fixture('open_library_trending_weekly.json'));
          }),
        ),
      );
      final page = await catalog.browse(ModernBooksCatalog.trending);
      expect(page.books.first.title, 'Atomic Habits');
      expect(page.hasMore, isTrue);
    });

    test('subject shelves ask for recent English books, most read', () async {
      Uri? asked;
      final catalog = ModernBooksCatalog(
        DiscoverHttp(
          client: MockClient((request) async {
            asked = request.url;
            return utf8Response('{"numFound": 0, "docs": []}');
          }),
        ),
      );
      await catalog.browse(catalog.shelves[1]);
      expect(asked!.queryParameters['q'], contains('first_publish_year'));
      expect(asked!.queryParameters['q'], contains('language:eng'));
      expect(asked!.queryParameters['sort'], 'readinglog');
    });

    test('details add the description from the work record', () async {
      final catalog = ModernBooksCatalog(
        DiscoverHttp(
          client: MockClient(
            (_) async =>
                utf8Response(fixture('open_library_work_atomic_habits.json')),
          ),
        ),
      );
      final book = await catalog.details(
        const DiscoverBook(
          source: DiscoverSource.modern,
          id: '/works/OL17930368W',
          title: 'Atomic Habits',
        ),
      );
      expect(book.description, startsWith('No matter your goals'));
      expect(book.subjects, contains('Habit'));
    });

    test('search lists modern books apart, without free duplicates', () async {
      DiscoverHttp answering(String body) =>
          DiscoverHttp(client: MockClient((_) async => utf8Response(body)));
      final repository = DiscoverRepository([
        StandardEbooksCatalog(
          answering(fixture('standard_ebooks_search_dracula.xml')),
        ),
        ModernBooksCatalog(
          answering(
            jsonEncode({
              'numFound': 2,
              'docs': [
                {
                  'key': '/works/OL1W',
                  'title': 'Dracula',
                  'author_name': ['Bram Stoker'],
                  'ebook_access': 'borrowable',
                },
                {
                  'key': '/works/OL2W',
                  'title': 'Dracula Daily',
                  'author_name': ['Matt Kirkland'],
                  'ebook_access': 'no_ebook',
                },
              ],
            }),
          ),
        ),
      ]);
      final result = await repository.searchAll('dracula');
      expect(result.books.single.source, DiscoverSource.standardEbooks);
      expect(result.modern.map((book) => book.title), ['Dracula Daily']);
    });
  });

  group('DiscoverHttp', () {
    test('sends a polite User-Agent and caches for the session', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.headers['User-Agent'], startsWith('Bookmunity/1.0'));
        return http.Response('{"ok": true}', 200);
      });
      final discoverHttp = DiscoverHttp(client: client);
      final url = Uri.parse('https://gutendex.com/books/');
      await Future.wait([discoverHttp.getJson(url), discoverHttp.getJson(url)]);
      await discoverHttp.getJson(url);
      expect(calls, 1);
      discoverHttp.clearCache();
      await discoverHttp.getJson(url);
      expect(calls, 2);
    });

    test('turns a maintenance page into a friendly error', () async {
      final discoverHttp = DiscoverHttp(
        client: MockClient((_) async => http.Response('<html>', 503)),
      );
      expect(
        () => discoverHttp.getText(Uri.parse('https://gutendex.com/books/')),
        throwsA(
          isA<DiscoverSourceException>().having(
            (e) => e.message,
            'message',
            'Project Gutenberg is temporarily unavailable.',
          ),
        ),
      );
    });
  });

  test('catalogue names become display names', () {
    expect(displayAuthorName('Austen, Jane'), 'Jane Austen');
    expect(
      displayAuthorName('Wells, H. G. (Herbert George), 1866-1946'),
      'H. G. Wells',
    );
    expect(displayAuthorName('Homer'), 'Homer');
  });
}
