// Prints the converter's lines for some pages, in reading order, with their
// boxes and estimated font size, for debugging the converter.
//
//   dart run tools/pdf_check/dump_lines.dart file.pdf [firstPage] [lastPage]
import 'dart:io';
import 'dart:typed_data';

import 'package:bookmunity/core/import/pdf/pdf_layout.dart';
import 'package:bookmunity/core/import/pdf/pdf_line_builder.dart';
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
    final raw = await page.loadText();
    final text = raw?.fullText ?? '';
    final rects = Float64List(text.length * 4);
    final charRects = raw?.charRects ?? const <PdfRect>[];
    for (var i = 0; i < text.length && i < charRects.length; i++) {
      rects[i * 4] = charRects[i].left;
      rects[i * 4 + 1] = charRects[i].top;
      rects[i * 4 + 2] = charRects[i].right;
      rects[i * 4 + 3] = charRects[i].bottom;
    }
    final layout = const PdfLineBuilder().build(
      PdfRawPageText(
        pageNumber: page.pageNumber,
        width: page.width,
        height: page.height,
        text: text,
        rects: rects,
      ),
    );
    stdout.writeln(
      '--- page ${page.pageNumber} (${page.width.round()}x${page.height.round()})',
    );
    for (final line in layout.lines) {
      String f(double v) => v.toStringAsFixed(0).padLeft(4);
      stdout.writeln(
        '${f(line.left)}-${f(line.right)} y${f(line.bottom)}-${f(line.top)} '
        '${line.size.toStringAsFixed(1).padLeft(5)}  ${line.text}',
      );
    }
  }
  await doc.dispose();
}
