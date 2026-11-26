import 'dart:io';

import 'package:bookmunity/core/db/app_database.dart';
import 'package:bookmunity/features/account/data/local_account_data_io.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('account_files');
    await Directory('${root.path}/books').create();
    await Directory('${root.path}/covers').create();
  });
  tearDown(() => root.delete(recursive: true));

  File file(String name) => File('${root.path}/$name');

  Future<File> touch(String name) async =>
      (await file(name).create(recursive: true))..writeAsStringSync('x');

  /// A real account database (same schema as the app) listing [hashes].
  Future<void> library(String fileName, List<String> hashes) async {
    final database = AppDatabase(NativeDatabase(file(fileName)));
    for (final hash in hashes) {
      await database.addBook(
        BooksCompanion.insert(
          title: hash,
          filePath: Value('${root.path}/books/$hash.epub'),
          coverPath: Value('${root.path}/covers/$hash.jpg'),
          fileHash: Value(hash),
          addedAt: DateTime(2026),
        ),
      );
    }
    await database.close();
  }

  test('removes the database and files only this account used', () async {
    await library('bookmunity_me.sqlite', ['mine', 'shared']);
    await library('bookmunity_amy.sqlite', ['shared', 'amys']);
    await library('bookmunity.sqlite', ['offline']);
    await touch('bookmunity_me.sqlite-wal');
    for (final hash in ['mine', 'shared', 'amys', 'offline']) {
      await touch('books/$hash.epub');
      await touch('covers/$hash.jpg');
    }
    await touch('covers/mine.png');
    await touch('unrelated.txt');

    await deleteLocalAccountFiles('me', documentsPath: root.path);

    expect(file('bookmunity_me.sqlite').existsSync(), isFalse);
    expect(file('bookmunity_me.sqlite-wal').existsSync(), isFalse);
    expect(file('books/mine.epub').existsSync(), isFalse);
    expect(file('covers/mine.jpg').existsSync(), isFalse);
    expect(file('covers/mine.png').existsSync(), isFalse);
    for (final kept in [
      'bookmunity_amy.sqlite',
      'bookmunity.sqlite',
      'books/shared.epub',
      'covers/shared.jpg',
      'books/amys.epub',
      'books/offline.epub',
      'unrelated.txt',
    ]) {
      expect(file(kept).existsSync(), isTrue, reason: kept);
    }
  });

  test('keeps every book file when another database is unreadable', () async {
    await library('bookmunity_me.sqlite', ['mine']);
    await touch('books/mine.epub');
    file('bookmunity_broken.sqlite').writeAsStringSync('not a database');

    await deleteLocalAccountFiles('me', documentsPath: root.path);

    expect(file('bookmunity_me.sqlite').existsSync(), isFalse);
    expect(file('books/mine.epub').existsSync(), isTrue);
  });

  test('does nothing harmful when the account has no database', () async {
    await touch('books/other.epub');
    await deleteLocalAccountFiles('me', documentsPath: root.path);
    expect(file('books/other.epub').existsSync(), isTrue);
  });
}
