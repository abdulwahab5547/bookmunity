import 'dart:io';

import 'package:bookmunity/core/db/file_storage_io.dart';
import 'package:bookmunity/core/import/import_storage_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('original_pdf');
  });

  tearDown(() => directory.delete(recursive: true));

  test('the original PDF is kept next to its EPUB', () async {
    final epub = File('${directory.path}/abc.epub')..writeAsBytesSync([1]);
    expect(originalPdfPathFor(epub.path), '${directory.path}/abc.pdf');
    expect(await findOriginalPdf(epub.path), isNull);
    await writeOriginalPdf(epub.path, [37, 80, 68, 70]);
    expect(await findOriginalPdf(epub.path), '${directory.path}/abc.pdf');
    expect(File('${directory.path}/abc.pdf').readAsBytesSync(), [
      37,
      80,
      68,
      70,
    ]);
    expect(await findOriginalPdf(null), isNull);
  });

  test('deleting the book file deletes the original too', () async {
    final epub = File('${directory.path}/abc.epub')..writeAsBytesSync([1]);
    await writeOriginalPdf(epub.path, [1]);
    await deleteStoredFile(epub.path);
    expect(epub.existsSync(), isFalse);
    expect(File('${directory.path}/abc.pdf').existsSync(), isFalse);
  });
}
