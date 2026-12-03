// Prints PDFium's raw text of some pages with control characters shown,
// for debugging the converter.
//
//   dart run tools/pdf_check/dump_raw.dart file.pdf [firstPage] [lastPage]
import 'dart:io';
import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart';

Future<void> main(List<String> args) async {
  await pdfrxInitialize();
  final doc = await PdfDocument.openData(
    Uint8List.fromList(File(args[0]).readAsBytesSync()),
  );
  final first = args.length > 1 ? int.parse(args[1]) : 1;
  final last = args.length > 2 ? int.parse(args[2]) : first;
  for (final page in doc.pages.where(
    (p) => p.pageNumber >= first && p.pageNumber <= last,
  )) {
    final text = (await page.loadText())?.fullText ?? '';
    final shown = text.runes.map((r) {
      if (r == 10) return '⏎\n';
      if (r < 32 || (r >= 0x7f && r < 0xa0) || r == 0xad || r == 0xfffe) {
        return '<U+${r.toRadixString(16).padLeft(4, '0')}>';
      }
      return String.fromCharCode(r);
    }).join();
    stdout.writeln('--- page ${page.pageNumber}\n$shown');
  }
  await doc.dispose();
}
