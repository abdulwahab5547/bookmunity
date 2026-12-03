import 'dart:convert';

import 'package:bookmunity/core/covers/book_covers.dart';
import 'package:bookmunity/core/covers/cover_lookup.dart';
import 'package:bookmunity/core/db/app_database.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Open Library's answer for title=Sapiens&author=Harari (trimmed).
const _sapiens = {
  'docs': [
    {
      'title': 'Sapiens/Homo Deus box set',
      'author_name': ['Yuval Noah Harari'],
      'cover_i': 8846275,
      'edition_count': 1,
    },
    {
      'title': 'Sapiens',
      'author_name': ['Yuval Noah Harari'],
      'cover_i': 15247651,
      'edition_count': 1,
    },
    {
      'title': 'Sapiens',
      'author_name': ['Yuval Noah Harari'],
      'cover_i': 8634250,
      'edition_count': 86,
    },
  ],
};

void main() {
  group('CoverLookup.pickCover', () {
    test('picks the matching work with the most editions', () {
      expect(
        CoverLookup.pickCover(
          _sapiens,
          title: 'Sapiens: A Brief History of Humankind',
          author: 'Yuval Noah Harari',
        ),
        'https://covers.openlibrary.org/b/id/8634250-M.jpg',
      );
    });

    test('rejects other titles and other authors', () {
      expect(
        CoverLookup.pickCover(_sapiens, title: 'Homo Deus', author: 'Harari'),
        '',
      );
      expect(
        CoverLookup.pickCover(
          _sapiens,
          title: 'Sapiens',
          author: 'Someone Else',
        ),
        '',
      );
      expect(
        CoverLookup.pickCover({'docs': []}, title: 'Sapiens', author: ''),
        '',
      );
    });

    test('without an author, only a well-known work matches', () {
      expect(
        CoverLookup.pickCover(_sapiens, title: 'Sapiens', author: 'UNKNOWN'),
        'https://covers.openlibrary.org/b/id/8634250-M.jpg',
      );
      expect(
        CoverLookup.pickCover(
          {
            'docs': [
              {'title': 'Notes', 'cover_i': 1, 'edition_count': 2},
            ],
          },
          title: 'Notes',
          author: '',
        ),
        '',
      );
    });

    test('compares titles and surnames loosely', () {
      expect(
        CoverLookup.matchTitle('The Time Machine: An Invention'),
        'timemachine',
      );
      expect(
        CoverLookup.matchTitle('Crime & Punishment (Penguin)'),
        'crimepunishment',
      );
      expect(CoverLookup.matchSurname('Austen, Jane'), 'austen');
      expect(CoverLookup.matchSurname('H. G. Wells'), 'wells');
      expect(CoverLookup.matchSurname('UNKNOWN'), '');
    });

    test('only https covers short enough for a post are shared', () {
      expect(isWebCover('https://covers.openlibrary.org/b/id/1-M.jpg'), isTrue);
      expect(isWebCover('http://example.org/cover.jpg'), isFalse);
      expect(isWebCover('/data/covers/abc.jpg'), isFalse);
      expect(isWebCover('https://example.org/${'x' * 500}'), isFalse);
    });
  });

  group('BookCovers', () {
    late AppDatabase db;
    var requests = 0;

    BookCovers covers(http.Response Function(http.Request) answer) =>
        BookCovers(
          db,
          CoverLookup(
            client: MockClient((request) async {
              requests++;
              return answer(request);
            }),
          ),
        );

    Future<Book> addBook(
      String title,
      String author, {
      String? coverUrl,
    }) async {
      final id = await db.addBook(
        BooksCompanion.insert(
          title: title,
          author: Value(author),
          bookKey: Value('$title|$author'),
          addedAt: DateTime(2026, 12, 1),
          coverUrl: Value(coverUrl),
        ),
      );
      return (await db.findBookById(id))!;
    }

    setUp(() {
      db = AppDatabase(NativeDatabase.memory(), syncEnabled: true);
      requests = 0;
    });
    tearDown(() => db.close());

    test('looks a cover up once, stores it and queues it for sync', () async {
      final book = await addBook('Sapiens', 'Yuval Noah Harari');
      final service = covers((_) => http.Response(jsonEncode(_sapiens), 200));
      await db.customStatement('UPDATE books SET dirty = 0');
      final url = await service.ensure(book);
      expect(url, 'https://covers.openlibrary.org/b/id/8634250-M.jpg');
      final stored = (await db.findBookById(book.id))!;
      expect(stored.coverUrl, url);
      expect(stored.dirty, isTrue);
      // Known now: no second request, even with the old row.
      expect(await service.ensure(book), url);
      expect(await service.ensure(stored), url);
      expect(requests, 1);
    });

    test('remembers that there is no cover, without a sync', () async {
      final book = await addBook('My Notes', 'Me Myself');
      final service = covers((_) => http.Response('{"docs": []}', 200));
      await db.customStatement('UPDATE books SET dirty = 0');
      expect(await service.ensure(book), isNull);
      final stored = (await db.findBookById(book.id))!;
      expect(stored.coverUrl, '');
      expect(stored.dirty, isFalse);
    });

    test('tries again next time when Open Library is down', () async {
      final book = await addBook('Sapiens', 'Yuval Noah Harari');
      final service = covers((_) => http.Response('busy', 503));
      expect(await service.ensure(book), isNull);
      expect((await db.findBookById(book.id))!.coverUrl, isNull);
    });

    test('backfill looks up only books never looked up', () async {
      await addBook('Sapiens', 'Yuval Noah Harari');
      await addBook('Dune', 'Frank Herbert', coverUrl: '');
      await addBook('Emma', 'Jane Austen', coverUrl: 'https://x.org/e.jpg');
      final titles = <String>[];
      final service = covers((request) {
        titles.add(request.url.queryParameters['title']!);
        return http.Response(jsonEncode(_sapiens), 200);
      });
      service.backfill(await db.getBooks());
      service.backfill(await db.getBooks());
      await pumpEventQueue();
      for (var i = 0; i < 20 && titles.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await pumpEventQueue();
      expect(titles, ['Sapiens']);
    });
  });
}
