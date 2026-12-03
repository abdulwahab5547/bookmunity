// Converts PDFs the way the app does and reports text that looks broken:
// words split in two, words glued together, sentences cut into separate
// paragraphs, stray page numbers or headers, and garbage characters.
//
//   dart run tools/pdf_check/check_pdf.dart book.pdf [more.pdf ...]
//   dart run tools/pdf_check/check_pdf.dart --text book.pdf   # also print text
//   dart run tools/pdf_check/check_pdf.dart --expect book.txt book.pdf
//
// With --expect, the converted words are compared with the text the PDF was
// made from and every difference is listed.
//
// Uses /usr/share/dict/words (macOS) to tell real words from fragments.
// PDFium is downloaded to a cache on first run (pdfrxInitialize).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:bookmunity/core/import/pdf/pdf_to_epub_converter.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

Future<void> main(List<String> arguments) async {
  final args = [...arguments];
  final printText = args.remove('--text');
  String? expectPath;
  final expectAt = args.indexOf('--expect');
  if (expectAt >= 0) {
    expectPath = args[expectAt + 1];
    args.removeRange(expectAt, expectAt + 2);
  }
  if (args.isEmpty) {
    stderr.writeln(
      'usage: check_pdf.dart [--text] [--expect source.txt] file.pdf ...',
    );
    exit(2);
  }
  final dictionary = WordList.load();
  final converter = PdfToEpubConverter(initialize: () => pdfrxInitialize());
  var problems = 0;
  for (final path in args) {
    final result = await converter.convert(
      Uint8List.fromList(File(path).readAsBytesSync()),
      filename: path.split('/').last,
    );
    final paragraphs = epubParagraphs(result.epub);
    stdout.writeln(
      '\n=== $path: ${result.pageCount} pages, '
      '${paragraphs.length} paragraphs${result.scanned ? ' (scanned)' : ''}',
    );
    if (printText) {
      for (final p in paragraphs) {
        stdout.writeln('  ¶ $p');
      }
    }
    // With the source text, the word comparison is exact; the dictionary
    // guesses would only add noise.
    final found = expectPath != null
        ? compareWords(paragraphs, File(expectPath).readAsStringSync())
        : findProblems(paragraphs, dictionary);
    problems += found.length;
    for (final problem in found) {
      stdout.writeln('  - $problem');
    }
    if (found.isEmpty) stdout.writeln('  no problems found');
  }
  stdout.writeln('\n$problems problem(s) in ${args.length} file(s)');
  exit(0);
}

/// Text of every heading and paragraph in the EPUB, in reading order.
List<String> epubParagraphs(Uint8List epub) {
  final archive = ZipDecoder().decodeBytes(epub);
  final chapters =
      archive.files
          .where(
            (f) =>
                f.isFile &&
                RegExp(r'chapter.*\.xhtml$|text.*\.xhtml$').hasMatch(f.name),
          )
          .toList()
        ..sort((a, b) => _natural(a.name).compareTo(_natural(b.name)));
  final paragraphs = <String>[];
  for (final file in chapters) {
    final html = String.fromCharCodes(file.content as List<int>);
    final xhtml = _utf8(file.content as List<int>) ?? html;
    for (final match in RegExp(
      r'<(p|h[1-6]|li|blockquote)[^>]*>(.*?)</\1>',
      dotAll: true,
    ).allMatches(xhtml)) {
      final text = _unescape(
        match
            .group(2)!
            .replaceAll(RegExp(r'<br\s*/?>'), ' / ')
            .replaceAll(RegExp(r'<[^>]+>'), ''),
      ).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isNotEmpty) paragraphs.add(text);
    }
  }
  return paragraphs;
}

String _natural(String name) =>
    name.replaceAllMapped(RegExp(r'\d+'), (m) => m[0]!.padLeft(6, '0'));

String? _utf8(List<int> bytes) {
  try {
    return const Utf8Decoder().convert(bytes);
  } catch (_) {
    return null;
  }
}

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&');

class WordList {
  WordList(this.words);

  final Set<String> words;

  static WordList load() {
    final file = File('/usr/share/dict/words');
    final words = file.existsSync()
        ? file.readAsLinesSync().map((w) => w.toLowerCase()).toSet()
        : <String>{};
    return WordList(words);
  }

  bool get available => words.isNotEmpty;

  /// Rough check that tolerates plurals and common endings.
  bool knows(String word) {
    final w = word.toLowerCase().replaceAll(RegExp("['’]s\$"), '');
    if (w.isEmpty || words.contains(w)) return true;
    for (final ending in [
      's',
      'es',
      'ed',
      'd',
      'ing',
      'ly',
      'er',
      'est',
      "n't",
      'ies',
    ]) {
      if (w.endsWith(ending) &&
          words.contains(w.substring(0, w.length - ending.length))) {
        return true;
      }
    }
    if (w.endsWith('ies') &&
        words.contains('${w.substring(0, w.length - 3)}y')) {
      return true;
    }
    if (w.endsWith('ing') &&
        words.contains('${w.substring(0, w.length - 3)}e')) {
      return true;
    }
    if (w.endsWith('ed') && words.contains(w.substring(0, w.length - 1))) {
      return true;
    }
    return false;
  }
}

final _wordPattern = RegExp(r"[A-Za-z]+(?:['’][A-Za-z]+)?");
final _terminal = RegExp('[.!?:;"”’)\\]»…—]\$');

List<String> findProblems(List<String> paragraphs, WordList base) {
  final problems = <String>{};
  // Words used more than once in the book are real words (names, British
  // spellings, jargon); glued and split words are one-offs.
  final counts = <String, int>{};
  for (final p in paragraphs) {
    for (final m in _wordPattern.allMatches(p)) {
      final w = m[0]!.toLowerCase();
      counts[w] = (counts[w] ?? 0) + 1;
    }
  }
  final dictionary = WordList({
    ...base.words,
    for (final e in counts.entries)
      if (e.value > 1) e.key,
  });
  String clip(String s, [int n = 90]) =>
      s.length <= n ? s : '${s.substring(0, n)}…';

  for (var i = 0; i < paragraphs.length; i++) {
    final p = paragraphs[i];
    // Garbage characters PDFium leaves for unmapped glyphs.
    if (RegExp('[�-\u0000-\u0008]').hasMatch(p)) {
      problems.add('garbage characters: "${clip(p)}"');
    }
    // A sentence cut into two paragraphs: no closing punctuation, and the
    // next paragraph starts in lower case.
    if (i + 1 < paragraphs.length &&
        !_terminal.hasMatch(p) &&
        RegExp(r'^\p{Ll}', unicode: true).hasMatch(paragraphs[i + 1]) &&
        p.length > 40) {
      problems.add(
        'sentence split across paragraphs: "…${p.substring(p.length > 50 ? p.length - 50 : 0)}" ¶ "${clip(paragraphs[i + 1], 50)}"',
      );
    }
    // A bare number paragraph (page number left in).
    if (RegExp(r'^[0-9]{1,4}$').hasMatch(p)) {
      problems.add('stray page number paragraph: "$p"');
    }
    // A number stuck inside running text, e.g. "the 112 river" from a page
    // break with the page number kept.
    for (final m in RegExp(
      r'\b\p{Ll}+ ([0-9]{1,4}) \p{Ll}+\b',
      unicode: true,
    ).allMatches(p)) {
      problems.add('number inside a sentence (page number?): "…${m[0]}…"');
    }
    if (!dictionary.available) continue;
    final tokens = _wordPattern.allMatches(p).map((m) => m[0]!).toList();
    for (var t = 0; t < tokens.length; t++) {
      final word = tokens[t];
      if (word.length < 3 || dictionary.knows(word)) continue;
      if (word[0].toUpperCase() == word[0]) continue; // names
      // Split word: this fragment joins with a neighbour into a real word.
      final next = t + 1 < tokens.length ? tokens[t + 1] : '';
      final prev = t > 0 ? tokens[t - 1] : '';
      if (next.isNotEmpty &&
          dictionary.knows('$word$next') &&
          !dictionary.knows(next)) {
        problems.add('word split in two: "$word $next"');
        continue;
      }
      if (prev.isNotEmpty &&
          dictionary.knows('$prev$word') &&
          !dictionary.knows(prev)) {
        continue; // reported with the previous fragment
      }
      // Glued words: splits into two real words.
      if (word.length >= 7) {
        for (var cut = 2; cut <= word.length - 2; cut++) {
          final a = word.substring(0, cut), b = word.substring(cut);
          if (a.length >= 3 &&
              b.length >= 3 &&
              dictionary.knows(a) &&
              dictionary.knows(b)) {
            problems.add('words glued together: "$word" ($a $b)');
            break;
          }
        }
      }
    }
  }
  return problems.toList();
}

/// Word-level differences between the converted text and the source text.
List<String> compareWords(List<String> paragraphs, String source) {
  List<String> words(String s) => s
      .replaceAll(RegExp('[‘’]'), "'")
      .replaceAll(RegExp('[“”]'), '"')
      .split(RegExp(r'[\s—–]+'))
      .map((w) => w.replaceAll(RegExp(r'^[^\w]+|[^\w]+$'), ''))
      .where((w) => w.isNotEmpty)
      .toList();
  final got = words(paragraphs.join(' '));
  final want = words(source);
  // Longest common subsequence on words, then report the gaps.
  final n = got.length, m = want.length;
  final dp = List.generate(n + 1, (_) => Uint32List(m + 1));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      dp[i][j] = got[i] == want[j]
          ? dp[i + 1][j + 1] + 1
          : (dp[i + 1][j] > dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1]);
    }
  }
  final problems = <String>[];
  var i = 0, j = 0;
  final extra = <String>[], missing = <String>[];
  void flush() {
    if (extra.isEmpty && missing.isEmpty) return;
    problems.add(
      'differs from source: got "${extra.join(' ')}" '
      'expected "${missing.join(' ')}" near "${want.sublist(j > 6 ? j - 6 : 0, j).join(' ')}"',
    );
    extra.clear();
    missing.clear();
  }

  while (i < n && j < m) {
    if (got[i] == want[j]) {
      flush();
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      extra.add(got[i++]);
    } else {
      missing.add(want[j++]);
    }
  }
  extra.addAll(got.sublist(i));
  missing.addAll(want.sublist(j));
  flush();
  return problems;
}
