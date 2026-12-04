import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../core/db/database_connection.dart';

/// Removes a deleted account from this device: its database file
/// (`bookmunity_<uid>.sqlite` and its journal files) and the book and cover
/// files only it used.
///
/// Book files are stored once per device by hash (`books/<hash>.epub`,
/// `books/<hash>.pdf` for a converted PDF's original, `covers/<hash>.*`) and shared between accounts, so a file is kept when
/// any other database on the device (another account, or the signed-out
/// library) still lists it. If another database can't be read, every book
/// file is kept, to be safe.
Future<void> deleteLocalAccountFiles(
  String uid, {
  String? documentsPath,
}) async {
  final root = documentsPath ?? (await getApplicationDocumentsDirectory()).path;
  final own = File('$root/${databaseFileName(uid)}');

  final mine = await _bookFiles(own);
  final others = <_BookFiles>[];
  var othersReadable = true;
  for (final entity in Directory(root).listSync()) {
    if (entity is! File || entity.path == own.path) continue;
    if (!_databaseName.hasMatch(entity.uri.pathSegments.last)) continue;
    try {
      others.addAll(await _bookFiles(entity));
    } catch (error) {
      debugPrint('Keeping book files; could not read ${entity.path}: $error');
      othersReadable = false;
    }
  }

  if (othersReadable) {
    final keptHashes = {for (final book in others) ?book.hash};
    final keptPaths = {
      for (final book in others) ...[?book.filePath, ?book.coverPath],
    };
    final candidates = <String>{};
    for (final book in mine) {
      final hash = book.hash;
      if (hash != null && keptHashes.contains(hash)) continue;
      candidates.addAll([?book.filePath, ?book.coverPath]);
      if (hash != null) {
        candidates.add('$root/books/$hash.epub');
        // The original of a book converted from PDF.
        candidates.add('$root/books/$hash.pdf');
        final covers = Directory('$root/covers');
        if (covers.existsSync()) {
          for (final cover in covers.listSync()) {
            if (cover.uri.pathSegments.last.startsWith('$hash.')) {
              candidates.add(cover.path);
            }
          }
        }
      }
    }
    for (final path in candidates) {
      // Only ever touch the app's own book and cover folders.
      final inStore =
          path.startsWith('$root/books/') || path.startsWith('$root/covers/');
      if (!inStore || keptPaths.contains(path)) continue;
      await _delete(File(path));
    }
  }

  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    await _delete(File('${own.path}$suffix'));
  }
}

/// `bookmunity.sqlite` (signed out) and `bookmunity_<uid>.sqlite`.
final _databaseName = RegExp(r'^bookmunity(_[A-Za-z0-9_-]+)?\.sqlite$');

typedef _BookFiles = ({String? hash, String? filePath, String? coverPath});

Future<List<_BookFiles>> _bookFiles(File database) async {
  if (!await database.exists()) return const [];
  final db = sqlite3.open(database.path, mode: OpenMode.readOnly);
  try {
    return [
      for (final row in db.select(
        'SELECT file_hash, file_path, cover_path FROM books',
      ))
        (
          hash: row['file_hash'] as String?,
          filePath: row['file_path'] as String?,
          coverPath: row['cover_path'] as String?,
        ),
    ];
  } finally {
    db.close();
  }
}

Future<void> _delete(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } on FileSystemException catch (error) {
    debugPrint('Could not delete ${file.path}: $error');
  }
}
