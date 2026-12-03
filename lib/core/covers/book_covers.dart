import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/app_providers.dart';
import '../db/app_database.dart';
import 'cover_lookup.dart';

/// Web covers for library books, so friends see the real cover in posts
/// and on the reader's shelves (they cannot see covers stored on this
/// device). Books from Discover come with one; books imported from the
/// device are looked up on Open Library once.
class BookCovers {
  BookCovers(this.database, this.lookup);

  final AppDatabase database;
  final CoverLookup lookup;

  final _inFlight = <int, Future<String?>>{};

  /// Books already tried this session, found or not.
  final _tried = <int>{};
  final _queue = <Book>[];
  var _draining = false;

  /// The book's web cover, looked up first if it never was. Null when
  /// there is none, or Open Library could not be reached (tried again
  /// next session).
  Future<String?> ensure(Book book) {
    final known = book.coverUrl;
    if (known != null) return Future.value(isWebCover(known) ? known : null);
    final running = _inFlight[book.id];
    if (running != null) return running;
    if (_tried.contains(book.id)) return _stored(book.id);
    final future = _look(book);
    _inFlight[book.id] = future;
    future.whenComplete(() {
      _inFlight.remove(book.id);
    });
    return future;
  }

  /// Looks up covers for [books] that have none yet, one at a time, in
  /// the background.
  void backfill(Iterable<Book> books) {
    _queue.addAll(
      books.where(
        (book) =>
            book.coverUrl == null &&
            !book.deleted &&
            !_tried.contains(book.id) &&
            !_queue.any((queued) => queued.id == book.id),
      ),
    );
    if (_draining) return;
    _draining = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (_queue.isNotEmpty) {
        await ensure(_queue.removeAt(0));
      }
    } finally {
      _draining = false;
    }
  }

  Future<String?> _look(Book book) async {
    _tried.add(book.id);
    try {
      final url = await lookup.find(title: book.title, author: book.author);
      await database.setCoverUrl(book.id, url);
      return url.isEmpty ? null : url;
    } on CoverLookupUnavailable catch (error) {
      debugPrint('No cover for "${book.title}" yet: $error');
      return null;
    }
  }

  Future<String?> _stored(int id) async {
    final book = await database.findBookById(id);
    final url = book?.coverUrl;
    return url != null && isWebCover(url) ? url : null;
  }
}

final coverLookupProvider = Provider<CoverLookup>((ref) => CoverLookup());

final bookCoversProvider = FutureProvider<BookCovers>((ref) async {
  final database = await ref.watch(databaseProvider.future);
  return BookCovers(database, ref.watch(coverLookupProvider));
});

/// Keeps looking up covers for library books that have none. Listened to
/// by the app shell.
final coverBackfillProvider = Provider<void>((ref) {
  final books = ref.watch(booksProvider).valueOrNull;
  if (books == null || books.every((book) => book.coverUrl != null)) return;
  unawaited(
    ref
        .read(bookCoversProvider.future)
        .then((covers) => covers.backfill(books))
        .catchError((Object error) => debugPrint('Cover backfill: $error')),
  );
});
