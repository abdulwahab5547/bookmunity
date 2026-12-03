import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Whether [url] can be shown to friends: https and short enough for a
/// post (the Firestore rules allow 500 characters).
bool isWebCover(String url) => url.startsWith('https://') && url.length <= 500;

/// The lookup could not reach Open Library; try again later.
class CoverLookupUnavailable implements Exception {
  const CoverLookupUnavailable(this.reason);

  final String reason;

  @override
  String toString() => 'Cover lookup unavailable: $reason';
}

/// Finds a cover on the web for a book imported from the device, through
/// Open Library's catalogue (https://openlibrary.org/dev/docs/api/search).
///
/// Only a confident match is used: the same title (ignoring subtitles,
/// articles and punctuation) and, when the book has one, the same author
/// surname. A wrong cover is worse than the generated one.
class CoverLookup {
  CoverLookup({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const _userAgent = 'Bookmunity/1.0 (ebook reader app)';

  /// The cover URL, or '' when Open Library has no confident match.
  /// Throws [CoverLookupUnavailable] when it cannot be reached.
  Future<String> find({required String title, required String author}) async {
    final wantedTitle = matchTitle(title);
    if (wantedTitle.isEmpty) return '';
    final surname = matchSurname(author);
    final url = Uri.https('openlibrary.org', '/search.json', {
      'title': _searchTitle(title),
      if (surname.isNotEmpty) 'author': author,
      'fields': 'title,author_name,cover_i,edition_count',
      'limit': '10',
    });
    final http.Response response;
    try {
      response = await _client
          .get(url, headers: const {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw const CoverLookupUnavailable('timed out');
    } on http.ClientException catch (error) {
      throw CoverLookupUnavailable(error.message);
    }
    if (response.statusCode != 200) {
      throw CoverLookupUnavailable('status ${response.statusCode}');
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const CoverLookupUnavailable('unexpected answer');
    }
    return pickCover(json, title: title, author: author);
  }

  /// The best cover in an Open Library search answer: among the confident
  /// matches, the work with the most editions.
  static String pickCover(
    Object? json, {
    required String title,
    required String author,
  }) {
    if (json is! Map) return '';
    final docs = json['docs'];
    if (docs is! List) return '';
    final wantedTitle = matchTitle(title);
    final surname = matchSurname(author);
    int? best;
    var bestEditions = -1;
    for (final doc in docs.whereType<Map>()) {
      final cover = doc['cover_i'];
      if (cover is! int || cover <= 0) continue;
      if (matchTitle('${doc['title'] ?? ''}') != wantedTitle) continue;
      if (surname.isNotEmpty) {
        final authors = (doc['author_name'] as List? ?? const []).map(
          (name) => matchSurname('$name'),
        );
        if (!authors.contains(surname)) continue;
      }
      final editions = doc['edition_count'] is int
          ? doc['edition_count'] as int
          : 0;
      // Without an author, only a well-known work is a safe match: a
      // personal PDF called "Notes" must not get some book's cover.
      if (surname.isEmpty && editions < 5) continue;
      if (editions > bestEditions) {
        best = cover;
        bestEditions = editions;
      }
    }
    return best == null
        ? ''
        : 'https://covers.openlibrary.org/b/id/$best-M.jpg';
  }

  /// Title for comparing: lower case, without subtitle, leading article or
  /// punctuation. "The Time Machine: An Invention" → "timemachine".
  static String matchTitle(String title) {
    var value = title.toLowerCase().trim();
    value = value.split(RegExp(r'[:;(\[]|\s[—–-]\s')).first.trim();
    value = value.replaceFirst(RegExp(r'^(the|a|an)\s+'), '');
    return value.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
  }

  /// Last name of the first author, lower case. Handles "First Last",
  /// "Last, First" and the importer's "UNKNOWN".
  static String matchSurname(String author) {
    final first = author.split(RegExp(r'\s*(?:;|&|\band\b)\s*')).first.trim();
    if (first.isEmpty || first.toUpperCase() == 'UNKNOWN') return '';
    final name = first.contains(',')
        ? first.split(',').first
        : first.split(RegExp(r'\s+')).last;
    return name.toLowerCase().replaceAll(
      RegExp(r'[^\p{L}]+', unicode: true),
      '',
    );
  }

  static String _searchTitle(String title) =>
      title.split(RegExp(r'[:;(\[]|\s[—–-]\s')).first.trim();
}
