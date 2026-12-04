import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

Future<List<int>> readPlatformFile(PlatformFile source) async {
  final path = source.path;
  if (path == null) throw const FormatException('FILE PATH UNAVAILABLE.');
  return File(path).readAsBytes();
}

Future<String> writeBookFile(String hash, List<int> bytes) async {
  final directory = await getApplicationDocumentsDirectory();
  final books = Directory('${directory.path}/books');
  await books.create(recursive: true);
  final file = File('${books.path}/$hash.epub');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<String> writeCoverFile(
  String hash,
  String extension,
  List<int> bytes,
) async {
  final directory = await getApplicationDocumentsDirectory();
  final covers = Directory('${directory.path}/covers');
  await covers.create(recursive: true);
  final file = File('${covers.path}/$hash.$extension');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<List<int>> readStoredBook(String path) => File(path).readAsBytes();

/// Where the original of a book converted from PDF is kept: next to the
/// EPUB, with the same name (`books/<hash>.pdf`).
String originalPdfPathFor(String epubPath) =>
    epubPath.replaceFirst(RegExp(r'\.epub$'), '.pdf');

/// Keeps the PDF a book was converted from, so the reader can open the
/// original pages when the conversion got something wrong.
Future<void> writeOriginalPdf(String epubPath, List<int> bytes) async {
  final path = originalPdfPathFor(epubPath);
  if (path == epubPath) return;
  await File(path).writeAsBytes(bytes, flush: true);
}

/// The original PDF of [epubPath], when the book was converted from one on
/// this device.
Future<String?> findOriginalPdf(String? epubPath) async {
  if (epubPath == null) return null;
  final path = originalPdfPathFor(epubPath);
  if (path == epubPath) return null;
  return await File(path).exists() ? path : null;
}
