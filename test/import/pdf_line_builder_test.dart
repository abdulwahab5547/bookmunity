import 'dart:typed_data';

import 'package:bookmunity/core/import/pdf/pdf_layout.dart';
import 'package:bookmunity/core/import/pdf/pdf_line_builder.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds PDFium-style page text: one box (left, top, right, bottom) per
/// character, with glyph boxes shaped like a real font's. Capitals and
/// digits sit on the baseline, g/p/y hang below it, and quotes float above
/// the x-height, which is what used to split lines.
class _Page {
  final _text = StringBuffer();
  final _rects = <double>[];

  /// Writes [text] from [x] on the baseline [base]; returns the x after it.
  double write(
    String text, {
    required double x,
    required double base,
    double size = 12,
  }) {
    for (final char in text.split('')) {
      final width = size * 0.5;
      final (bottom, top) = switch (char) {
        ' ' => (base, base),
        '“' ||
        '”' ||
        '‘' ||
        '’' ||
        "'" ||
        '"' => (base + size * 0.45, base + size * 0.7),
        ',' || ';' => (base - size * 0.15, base + size * 0.1),
        '.' => (base, base + size * 0.1),
        _ when 'gjpqy'.contains(char) => (base - size * 0.2, base + size * 0.5),
        _ when RegExp(r'[A-Z0-9bdfhklt]').hasMatch(char) => (
          base,
          base + size * 0.7,
        ),
        _ => (base, base + size * 0.5),
      };
      _text.write(char);
      _rects.addAll([x, top, char == ' ' ? x : x + width, bottom]);
      x += width;
    }
    return x;
  }

  /// A character PDFium adds without a box: a line break, U+0002, …
  void control(String text) {
    for (final char in text.split('')) {
      _text.write(char);
      _rects.addAll([0, 0, 0, 0]);
    }
  }

  List<PdfTextLine> lines() => const PdfLineBuilder()
      .build(
        PdfRawPageText(
          pageNumber: 1,
          width: 595,
          height: 842,
          text: _text.toString(),
          rects: Float64List.fromList(_rects),
        ),
      )
      .lines;
}

void main() {
  test('quotes and apostrophes stay on their line', () {
    final page = _Page()
      ..write('“It’s mine,” she said, “quite', x: 72, base: 700)
      ..control('\r\n')
      ..write('mine.”', x: 72, base: 685);
    expect(page.lines().map((line) => line.text), [
      '“It’s mine,” she said, “quite',
      'mine.”',
    ]);
  });

  test('a small raised digit becomes a superscript in the same line', () {
    final page = _Page();
    final x = page.write('a neighbourhood,', x: 72, base: 700);
    final after = page.write('1', x: x, base: 705, size: 7);
    page.write(' this truth', x: after, base: 700);
    expect(page.lines().single.text, 'a neighbourhood,¹ this truth');
  });

  test(
    'a line break PDFium adds inside a line (a style change) is ignored',
    () {
      final page = _Page();
      final x = page.write('Small', x: 72, base: 700);
      page
        ..control('\r\n')
        ..write('caps here', x: x + 6, base: 700);
      expect(page.lines().single.text, 'Small caps here');
    },
  );

  test('U+0002 at the end of a line is the hyphen printed there', () {
    final page = _Page()
      ..write('The keeper walked north', x: 72, base: 700)
      ..control('\u0002')
      ..write('ward along the shore.', x: 72, base: 685);
    expect(page.lines().map((line) => line.text), [
      'The keeper walked north-',
      'ward along the shore.',
    ]);
  });

  test(
    'a drop cap joins its line, and the lines beside it are not indented',
    () {
      final page = _Page()
        ..write('I', x: 72, base: 664, size: 36)
        ..control('\r\n')
        ..write('t is a truth universally', x: 100, base: 680)
        ..control('\r\n')
        ..write('acknowledged, that a single', x: 100, base: 666)
        ..control('\r\n')
        ..write('man in possession of a fortune', x: 72, base: 652);
      final lines = page.lines();
      expect(lines.map((line) => line.text), [
        'I${PdfLineBuilder.dropCapJoin}t is a truth universally',
        'acknowledged, that a single',
        'man in possession of a fortune',
      ]);
      expect(lines.map((line) => line.left), everyElement(72));
    },
  );

  test('the baseline ignores descenders and commas', () {
    final page = _Page()..write('happy, gray days', x: 72, base: 700);
    final line = page.lines().single;
    expect(line.baseline, 700);
    expect(line.bottom, lessThan(700));
  });

  test('a justified line stretched by wide gaps stays one line', () {
    final page = _Page();
    // Word spacing stretched to fill the line before a long address.
    var x = page.write('US', x: 72, base: 700);
    x = page.write('Census', x: x + 40, base: 700);
    x = page.write('Bureau,', x: x + 40, base: 700);
    page
      ..write('accessed', x: x + 40, base: 700)
      ..control('\r\n')
      ..write('https://example.org/data.html.', x: 72, base: 685);
    expect(page.lines().map((line) => line.text), [
      'US Census Bureau, accessed',
      'https://example.org/data.html.',
    ]);
  });

  test('a gutter shared by several lines still splits columns', () {
    final page = _Page();
    for (var row = 0; row < 3; row++) {
      final base = 700.0 - row * 15;
      page
        ..write('left column text', x: 72, base: base)
        ..write('right column text', x: 320, base: base)
        ..control('\r\n');
    }
    final texts = page.lines().map((line) => line.text).toList();
    expect(texts.where((text) => text == 'left column text'), hasLength(3));
    expect(texts.where((text) => text == 'right column text'), hasLength(3));
  });
}
