import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// One Project Gutenberg book in the bundled catalogue.
class GutenbergEntry {
  const GutenbergEntry({
    required this.id,
    required this.title,
    required this.authors,
    required this.languages,
    required this.downloads,
    required this.topics,
    required this.year,
  });

  final int id;
  final String title;
  final List<String> authors;
  final List<String> languages;

  /// Downloads in the last 30 days when the catalogue was built.
  final int downloads;

  /// Bit i set when [GutenbergIndex.topics] i applies.
  final int topics;

  /// Year Gutenberg released it (0 when unknown).
  final int year;
}

/// The Gutenberg catalogue shipped with the app
/// (`assets/gutenberg/catalog.json.gz`, built by
/// `tools/gutenberg_index/build_index.py`). Browsing and search run on the
/// phone: instant, and independent of gutenberg.org and Gutendex, which
/// are often slow or down.
class GutenbergIndex {
  GutenbergIndex(this.entries, {this.topics = const [], this.built = ''})
    : _haystacks = [for (final entry in entries) _haystack(entry)];

  static const asset = 'assets/gutenberg/catalog.json.gz';

  /// Most downloaded first.
  final List<GutenbergEntry> entries;
  final List<String> topics;

  /// Date the catalogue was built (YYYY-MM-DD).
  final String built;
  final List<String> _haystacks;

  late final List<GutenbergEntry> newest = [...entries]
    ..sort((a, b) => b.id.compareTo(a.id));

  /// Loads the bundled catalogue; decoding runs off the UI thread.
  static Future<GutenbergIndex> load() async {
    final data = await rootBundle.load(asset);
    return compute(decode, data.buffer.asUint8List());
  }

  /// Decodes the gzipped JSON written by the build script.
  static GutenbergIndex decode(Uint8List gzipped) {
    final json =
        jsonDecode(utf8.decode(const GZipDecoder().decodeBytes(gzipped)))
            as Map<String, dynamic>;
    return fromJson(json);
  }

  static GutenbergIndex fromJson(Map<String, dynamic> json) {
    final entries = <GutenbergEntry>[];
    for (final row in (json['books'] as List).cast<List>()) {
      final authors = row[2] as String;
      final languages = row[3] as String;
      entries.add(
        GutenbergEntry(
          id: row[0] as int,
          title: row[1] as String,
          authors: authors.isEmpty ? const [] : authors.split('; '),
          languages: languages.isEmpty ? const [] : languages.split(','),
          downloads: row[4] as int,
          topics: row[5] as int,
          year: row[6] as int,
        ),
      );
    }
    return GutenbergIndex(
      entries,
      topics: (json['topics'] as List? ?? const []).cast<String>(),
      built: json['built'] as String? ?? '',
    );
  }

  /// Books with [topic] (one of [topics]), most downloaded first.
  List<GutenbergEntry> withTopic(String topic) {
    final bit = topics.indexOf(topic);
    if (bit < 0) return const [];
    return [
      for (final entry in entries)
        if (entry.topics & (1 << bit) != 0) entry,
    ];
  }

  /// Books whose title or author contains every word of [query] (case and
  /// accents ignored), most downloaded first.
  List<GutenbergEntry> search(String query) {
    final words = normalize(
      query,
    ).split(' ').where((word) => word.isNotEmpty).toList();
    if (words.isEmpty) return const [];
    return [
      for (var i = 0; i < entries.length; i++)
        if (words.every(_haystacks[i].contains)) entries[i],
    ];
  }

  static String _haystack(GutenbergEntry entry) =>
      ' ${normalize('${entry.title} ${entry.authors.join(' ')}')} ';

  /// Lower case, common accents folded, punctuation as spaces.
  static String normalize(String value) {
    final lower = value.toLowerCase();
    final buffer = StringBuffer();
    for (final rune in lower.runes) {
      final char = String.fromCharCode(rune);
      buffer.write(_folded[char] ?? char);
    }
    return buffer
        .toString()
        .replaceAll(RegExp(r"['’]"), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .trim();
  }

  static const _folded = {
    'à': 'a', 'á': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', //
    'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ì': 'i', //
    'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', 'ò': 'o', 'ó': 'o', //
    'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o', 'ù': 'u', 'ú': 'u', //
    'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y', 'æ': 'ae', 'œ': 'oe', //
    'ß': 'ss',
  };
}
