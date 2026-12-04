import 'dart:math' as math;

import 'pdf_layout.dart';

/// Turns PDFium's raw page text (characters plus their boxes) into text
/// lines in reading order.
///
/// PDFium joins text that shares a baseline into one line even when it
/// belongs to two columns, so lines are split at wide horizontal gaps, and
/// two-column pages are re-ordered column by column.
class PdfLineBuilder {
  const PdfLineBuilder();

  static const _ligatures = {
    'ﬀ': 'ff',
    'ﬁ': 'fi',
    'ﬂ': 'fl',
    'ﬃ': 'ffi',
    'ﬄ': 'ffl',
    'ﬅ': 'st',
    'ﬆ': 'st',
  };

  // Glyphs whose box spans roughly the cap height (no descender), so their
  // height is a stable proxy for the font size.
  static final _tallGlyph = RegExp(r'[A-Z0-9bdfhklt]');
  static final _shortGlyph = RegExp(r'[acemnorsuvwxz]');

  PdfPageLayout build(PdfRawPageText raw) {
    final segments = segment(raw);
    return PdfPageLayout(
      pageNumber: raw.pageNumber,
      width: raw.width,
      height: raw.height,
      lines: orderColumns(segments, raw.width),
    );
  }

  /// Splits raw text into line segments.
  ///
  /// A new segment starts at a line break, a wide gap (a column gutter), a
  /// jump back to the left, or a change of baseline. Only letters and
  /// digits set the baseline: quotes, apostrophes, commas and dashes sit
  /// high or low in their line, so they only need to overlap it. Small
  /// raised digits are footnote references and become superscripts.
  List<PdfTextLine> segment(PdfRawPageText raw) {
    final text = raw.text;
    final rects = raw.rects;
    final lines = <PdfTextLine>[];
    final buffer = StringBuffer();
    final heights = <double>[];
    final glyphs = <String>[];
    var left = double.infinity;
    var right = double.negativeInfinity;
    var top = double.negativeInfinity;
    var bottom = double.infinity;
    double? lastRight;
    double? lastTop;
    double? lastBottom;
    var lastHeight = 0.0;
    // Baseline (lowest bottom of full-size letters without descenders) and
    // letter height of the current segment.
    double? base;
    var letterHeight = 0.0;
    // PDFium reported a line break; it holds only if the next glyph is not
    // on the same line, just to the right.
    var pendingBreak = false;

    void flush() {
      final value = _cleanText(buffer.toString());
      if (value.isNotEmpty && left.isFinite) {
        lines.add(
          PdfTextLine(
            text: value,
            left: left,
            top: top,
            right: right,
            bottom: bottom,
            size: estimateSize(glyphs, heights),
            baseline: base,
          ),
        );
      }
      buffer.clear();
      heights.clear();
      glyphs.clear();
      left = double.infinity;
      right = double.negativeInfinity;
      top = double.negativeInfinity;
      bottom = double.infinity;
      lastRight = null;
      lastTop = null;
      lastBottom = null;
      lastHeight = 0;
      base = null;
      letterHeight = 0;
    }

    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (char == '\n' || char == '\r') {
        if (lastRight == null) {
          flush();
        } else {
          pendingBreak = true;
        }
        continue;
      }
      final index = i * 4;
      if (index + 3 >= rects.length) {
        buffer.write(char);
        continue;
      }
      final l = rects[index];
      final t = rects[index + 1];
      final r = rects[index + 2];
      final b = rects[index + 3];
      final h = t - b;
      final visible = r > l && h > 0 && char.trim().isNotEmpty;
      if (!visible && pendingBreak) continue;
      var written = char;
      if (visible) {
        final letter = _letterOrDigit.hasMatch(char);
        final previousRight = lastRight;
        if (previousRight != null) {
          final scale = letterHeight > 0
              ? math.max(letterHeight, letter ? h : 0.0)
              : math.max(lastHeight, h);
          final gap = l - previousRight;
          final jumpedBack = l < previousRight - scale * 4;
          bool newBaseline;
          final lineBase = base;
          if (letter && !_descender.hasMatch(char) && lineBase != null) {
            newBaseline = (b - lineBase).abs() > scale * 0.9;
          } else {
            // Punctuation, descenders, or no letter yet: the glyph must
            // overlap the segment's height (with some slack).
            final slack = scale * 0.5;
            final bandTop = lineBase != null
                ? lineBase + letterHeight
                : lastTop!;
            final bandBottom = lineBase ?? lastBottom!;
            newBaseline = b > bandTop + slack || t < bandBottom - slack;
          }
          final sameLine = !(gap > scale * 2.2 || jumpedBack || newBaseline);
          // After a break PDFium reported, a letter of a very different
          // size is other text: a drop cap and the line beside it.
          final resized =
              pendingBreak &&
              letter &&
              letterHeight > 0 &&
              (h < letterHeight * 0.45 || h > letterHeight * 2.2);
          if (!sameLine || resized || (pendingBreak && gap < -scale * 0.2)) {
            flush();
          } else if (pendingBreak &&
              gap > scale * 0.15 &&
              !_digit.hasMatch(char) &&
              !buffer.toString().endsWith(' ')) {
            buffer.write(' ');
          }
        }
        pendingBreak = false;
        final lineBase = base;
        final superscript =
            _digit.hasMatch(char) &&
            lineBase != null &&
            letterHeight > 0 &&
            h < letterHeight * 0.8 &&
            b > lineBase + letterHeight * 0.25;
        if (superscript) {
          written = _superscripts[char]!;
        } else {
          if (letter && h > letterHeight) letterHeight = h;
          if (letter &&
              !_descender.hasMatch(char) &&
              h >= letterHeight * 0.75 &&
              (lineBase == null || b < lineBase)) {
            base = b;
          }
          heights.add(h);
          glyphs.add(char);
        }
        left = math.min(left, l);
        right = math.max(right, r);
        top = math.max(top, t);
        bottom = math.min(bottom, b);
        lastRight = r;
        lastTop = t;
        lastBottom = b;
        lastHeight = h;
      }
      buffer.write(written);
    }
    flush();
    return mergeStretchedLines(mergeDropCaps(lines));
  }

  /// Joins pieces of one line that a wide gap split apart, when the gap is
  /// only stretched word spacing: a justified line that had to fit a long
  /// web address or a big word gets gaps several letters wide. A column
  /// gutter or a table column is a gap at the same place on several lines
  /// of the page; a stretched line's gaps line up with nothing.
  static List<PdfTextLine> mergeStretchedLines(List<PdfTextLine> lines) {
    if (lines.length < 2) return lines;
    bool sameRow(PdfTextLine a, PdfTextLine b) {
      final size = math.max(a.size, b.size);
      return (a.baseline - b.baseline).abs() < size * 0.3 &&
          b.left > a.right &&
          (a.size - b.size).abs() < size * 0.2;
    }

    // Every gap between neighbouring pieces of a row.
    final gaps = <({int index, double left, double right})>[];
    for (var i = 0; i + 1 < lines.length; i++) {
      if (sameRow(lines[i], lines[i + 1])) {
        gaps.add((index: i, left: lines[i].right, right: lines[i + 1].left));
      }
    }
    if (gaps.isEmpty) return lines;
    final lonely = <int>{};
    for (final gap in gaps) {
      // Gaps on other rows that overlap this one horizontally.
      final shared = gaps
          .where(
            (other) =>
                other.index != gap.index &&
                other.left < gap.right &&
                other.right > gap.left,
          )
          .length;
      if (shared < 2) lonely.add(gap.index);
    }
    if (lonely.isEmpty) return lines;
    final merged = <PdfTextLine>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (merged.isNotEmpty && lonely.contains(i - 1)) {
        final previous = merged.removeLast();
        merged.add(
          PdfTextLine(
            text: '${previous.text.trimRight()} ${line.text.trimLeft()}',
            left: previous.left,
            top: math.max(previous.top, line.top),
            right: line.right,
            bottom: math.min(previous.bottom, line.bottom),
            size: math.max(previous.size, line.size),
            baseline: previous.baseline,
          ),
        );
      } else {
        merged.add(line);
      }
    }
    return merged;
  }

  /// Joins a drop cap (one big initial set beside the first lines of a
  /// paragraph) to the line it starts. The join is marked with
  /// [dropCapJoin]; the text analyzer decides whether it is part of the
  /// word ("I" + "t is") or a word of its own ("A" + "long time").
  static List<PdfTextLine> mergeDropCaps(List<PdfTextLine> lines) {
    if (lines.length < 2) return lines;
    final sizes = [for (final line in lines) line.size]..sort();
    final typical = sizes[sizes.length ~/ 2];
    final result = [...lines];
    for (final cap in lines) {
      final text = cap.text.trim();
      if (!_dropCap.hasMatch(text) || cap.size < typical * 1.8) continue;
      PdfTextLine? first;
      for (final line in result) {
        if (identical(line, cap)) continue;
        final besideIt =
            line.left >= cap.right - cap.size * 0.1 &&
            line.left <= cap.right + cap.size * 0.8;
        final nearTop =
            line.top <= cap.top + cap.size * 0.3 && line.top >= cap.bottom;
        if (besideIt && nearTop && (first == null || line.top > first.top)) {
          first = line;
        }
      }
      if (first == null) continue;
      final index = result.indexOf(first);
      result[index] = PdfTextLine(
        text: '$text$dropCapJoin${first.text}',
        left: cap.left,
        top: first.top,
        right: first.right,
        bottom: first.bottom,
        size: first.size,
        baseline: first.baseline,
      );
      // The other lines beside the cap are not indented: they start where
      // the cap does, like the rest of the paragraph.
      for (var i = 0; i < result.length; i++) {
        final line = result[i];
        if (i == index || identical(line, cap)) continue;
        final besideIt =
            line.left >= cap.right - cap.size * 0.1 &&
            line.left <= cap.right + cap.size * 0.8 &&
            line.top < first.top &&
            line.top > cap.bottom;
        if (besideIt) result[i] = line.copyWith(left: cap.left);
      }
      result.remove(cap);
    }
    return result;
  }

  /// Marks where a drop cap was joined to its line (see [mergeDropCaps]).
  static const dropCapJoin = '\u2063';

  // One or two capitals, possibly after an opening quote.
  static final _dropCap = RegExp('^[“"‘\']?\\p{Lu}{1,2}\$', unicode: true);

  static final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _digit = RegExp(r'[0-9]');
  // Letters whose box reaches below the baseline.
  static final _descender = RegExp(r'[gjpqyQ,;]');
  static const _superscripts = {
    '0': '⁰',
    '1': '¹',
    '2': '²',
    '3': '³',
    '4': '⁴',
    '5': '⁵',
    '6': '⁶',
    '7': '⁷',
    '8': '⁸',
    '9': '⁹',
  };

  /// Font size estimated from glyph heights: capitals, digits and ascenders
  /// are about 0.7 em tall, x-height letters about 0.5 em.
  static double estimateSize(List<String> glyphs, List<double> heights) {
    final tall = <double>[];
    final short = <double>[];
    var maxHeight = 0.0;
    for (var i = 0; i < glyphs.length; i++) {
      final height = heights[i];
      maxHeight = math.max(maxHeight, height);
      if (_tallGlyph.hasMatch(glyphs[i])) {
        tall.add(height);
      } else if (_shortGlyph.hasMatch(glyphs[i])) {
        short.add(height);
      }
    }
    if (tall.isNotEmpty) return _median(tall) / 0.7;
    if (short.isNotEmpty) return _median(short) / 0.5;
    return maxHeight / 0.75;
  }

  static double _median(List<double> values) {
    final sorted = [...values]..sort();
    return sorted[sorted.length ~/ 2];
  }

  String _cleanText(String value) {
    var result = value;
    _ligatures.forEach((from, to) => result = result.replaceAll(from, to));
    // PDFium reports any hyphen at a line break as U+0002 (and joins the
    // next line on); keep it as a hyphen. A soft hyphen (U+00AD) only marks
    // a hyphenation point, so it is kept as [softHyphen] for the analyzer.
    result = result.replaceAll(RegExp('\u0002\\s*\$'), '-');
    final soft = RegExp('\u00AD\\s*\$').hasMatch(result);
    result = result
        .replaceAll(
          RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F\u00AD\uFFFD\uFFFE]'),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return soft && result.isNotEmpty ? '$result$softHyphen' : result;
  }

  /// Ends a line whose last word was split at a soft hyphen.
  static const softHyphen = '\u00AD';

  /// Re-orders lines column by column when the page has two columns.
  /// Lines that span the gutter (titles, full-width headings) stay where
  /// they are and separate column blocks above and below them. So does a
  /// heading that fits in one column but has nothing beside it in the
  /// other ("Chapter II" set across the page, but short).
  List<PdfTextLine> orderColumns(List<PdfTextLine> lines, double pageWidth) {
    final gutter = findGutter(lines, pageWidth);
    if (gutter == null) return lines;
    final sorted = [...lines]..sort((a, b) => b.top.compareTo(a.top));
    final sizes = [for (final line in lines) line.size]..sort();
    final typical = sizes[sizes.length ~/ 2];
    bool alone(PdfTextLine line) {
      final leftSide = line.right <= gutter;
      final margin = line.size * 0.5;
      return !lines.any(
        (other) =>
            (leftSide ? other.left >= gutter : other.right <= gutter) &&
            other.top > line.bottom - margin &&
            other.bottom < line.top + margin,
      );
    }

    final result = <PdfTextLine>[];
    final leftColumn = <PdfTextLine>[];
    final rightColumn = <PdfTextLine>[];
    void flushColumns() {
      result
        ..addAll(leftColumn)
        ..addAll(rightColumn);
      leftColumn.clear();
      rightColumn.clear();
    }

    for (final line in sorted) {
      final heading = line.size >= typical * 1.15 && alone(line);
      if (line.right <= gutter && !heading) {
        leftColumn.add(line);
      } else if (line.left >= gutter && !heading) {
        rightColumn.add(line);
      } else {
        flushColumns();
        result.add(line);
      }
    }
    flushColumns();
    return result;
  }

  /// The x position of a column gutter, or null for single-column pages.
  double? findGutter(List<PdfTextLine> lines, double pageWidth) {
    if (lines.length < 8 || pageWidth <= 0) return null;
    double? best;
    double? bandStart;
    var bestCrossing = 1 << 30;
    var extending = false;
    for (var x = pageWidth * 0.3; x <= pageWidth * 0.7; x += 2) {
      var crossing = 0;
      var leftCount = 0;
      var rightCount = 0;
      var leftWidth = 0.0;
      var rightWidth = 0.0;
      for (final line in lines) {
        if (line.right <= x) {
          leftCount++;
          leftWidth += line.width;
        } else if (line.left >= x) {
          rightCount++;
          rightWidth += line.width;
        } else {
          crossing++;
        }
      }
      if (leftCount < 4 || rightCount < 4) {
        extending = false;
        continue;
      }
      // Both sides must hold real text columns, not a strip of page
      // numbers in a table of contents.
      if (leftWidth / leftCount < pageWidth * 0.22 ||
          rightWidth / rightCount < pageWidth * 0.22) {
        extending = false;
        continue;
      }
      if (crossing < bestCrossing) {
        bestCrossing = crossing;
        bandStart = x;
        best = x;
      } else if (crossing == bestCrossing && extending) {
        // Extend the empty band; the gutter is its middle.
        best = x;
      }
      extending = crossing == bestCrossing;
    }
    if (best != null && bandStart != null) best = (bandStart + best) / 2;
    if (best == null) return null;
    if (bestCrossing > lines.length * 0.2) return null;
    final gutter = best;
    // The columns must sit side by side for a good part of the page.
    final leftLines = lines.where((line) => line.right <= gutter);
    final rightLines = lines.where((line) => line.left >= gutter);
    final leftTop = leftLines.map((line) => line.top).reduce(math.max);
    final leftBottom = leftLines.map((line) => line.bottom).reduce(math.min);
    final rightTop = rightLines.map((line) => line.top).reduce(math.max);
    final rightBottom = rightLines.map((line) => line.bottom).reduce(math.min);
    final overlap =
        math.min(leftTop, rightTop) - math.max(leftBottom, rightBottom);
    final span =
        math.max(leftTop, rightTop) - math.min(leftBottom, rightBottom);
    if (span <= 0 || overlap / span < 0.3) return null;
    return gutter;
  }
}
