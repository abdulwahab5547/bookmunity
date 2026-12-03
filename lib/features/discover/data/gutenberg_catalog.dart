import 'discover_catalog.dart';
import 'discover_http.dart';
import 'discover_models.dart';
import 'gutenberg_index.dart';

/// Project Gutenberg. Listings and search come from the catalogue bundled
/// with the app ([GutenbergIndex]), so they are instant and keep working
/// while gutenberg.org or Gutendex are down. Book details (summary,
/// subjects, file size) and files come from Gutenberg's own server, with
/// its official mirror as a fallback.
class GutenbergCatalog implements DiscoverCatalog {
  GutenbergCatalog(this.http, {Future<GutenbergIndex> Function()? index})
    : _load = index ?? GutenbergIndex.load;

  final DiscoverHttp http;
  final Future<GutenbergIndex> Function() _load;
  Future<GutenbergIndex>? _index;

  static const site = 'https://www.gutenberg.org';

  /// Serves Gutenberg's files when www.gutenberg.org is down.
  static const mirror = 'https://gutenberg.pglaf.org';
  static const pageSize = 32;

  static const popular = DiscoverShelf('popular', 'Popular');
  static const newest = DiscoverShelf('newest', 'Recently added');

  /// Shelf names for the catalogue's topics (see the build script).
  static const topicNames = {
    'adventure': 'Adventure',
    'science fiction': 'Science fiction',
    'detective': 'Mystery',
    'love stories': 'Romance',
    'horror': 'Horror',
    'children': 'Children',
    'poetry': 'Poetry',
    'philosophy': 'Philosophy',
    'history': 'History',
    'humor': 'Humour',
  };

  Future<GutenbergIndex> get index => _index ??= _load().catchError((
    Object error,
  ) {
    // Let the next call try again.
    _index = null;
    throw DiscoverSourceException('The Gutenberg catalogue could not load.');
  });

  @override
  DiscoverSource get source => DiscoverSource.gutenberg;

  @override
  List<DiscoverShelf> get shelves => [
    popular,
    newest,
    for (final entry in topicNames.entries)
      DiscoverShelf('topic:${entry.key}', entry.value),
  ];

  @override
  Future<DiscoverPage> browse(DiscoverShelf shelf, {int page = 1}) async {
    final catalogue = await index;
    final entries = shelf == newest
        ? catalogue.newest
        : shelf.id.startsWith('topic:')
        ? catalogue.withTopic(shelf.id.substring('topic:'.length))
        : catalogue.entries;
    return _page(entries, page);
  }

  @override
  Future<DiscoverPage> search(String query, {int page = 1}) async =>
      _page((await index).search(query), page);

  static DiscoverPage _page(List<GutenbergEntry> entries, int page) {
    final start = (page - 1) * pageSize;
    if (start >= entries.length) return DiscoverPage.empty;
    final end = (start + pageSize).clamp(0, entries.length);
    return DiscoverPage(
      books: [for (final entry in entries.sublist(start, end)) book(entry)],
      hasMore: end < entries.length,
      total: entries.length,
    );
  }

  static DiscoverBook book(GutenbergEntry entry) {
    final id = entry.id;
    return DiscoverBook(
      source: DiscoverSource.gutenberg,
      id: '$id',
      title: entry.title,
      authors: entry.authors,
      coverUrl: '$mirror/cache/epub/$id/pg$id.cover.medium.jpg',
      languages: entry.languages,
      popularity: entry.downloads,
      pageUrl: '$site/ebooks/$id',
      download: DownloadOption(
        urls: [
          '$site/ebooks/$id.epub3.images',
          '$mirror/cache/epub/$id/pg$id-images-3.epub',
        ],
        format: BookFormat.epub,
      ),
    );
  }

  /// Adds the summary and subjects from the book's RDF record, and the
  /// file size. Both are optional: the book can be downloaded without.
  @override
  Future<DiscoverBook> details(DiscoverBook book) async {
    var result = book;
    for (final base in [site, mirror]) {
      try {
        final rdf = await http.getText(
          Uri.parse('$base/cache/epub/${book.id}/pg${book.id}.rdf'),
          timeout: const Duration(seconds: 10),
        );
        result = withRdf(result, rdf);
        break;
      } on DiscoverOfflineException {
        rethrow;
      } catch (_) {
        // Try the mirror.
      }
    }
    final download = result.download;
    if (download == null || download.sizeBytes != null) return result;
    for (final url in download.urls) {
      final size = await http.contentLength(Uri.parse(url));
      if (size != null && size > 0) {
        return result.copyWith(download: download.withSize(size));
      }
    }
    return result;
  }

  /// Summary (`pgterms:marc520`) and subjects from a Gutenberg RDF file.
  static DiscoverBook withRdf(DiscoverBook book, String rdf) {
    final summary = RegExp(
      r'<pgterms:marc520>([\s\S]*?)</pgterms:marc520>',
    ).firstMatch(rdf)?[1];
    final subjects = <String>{
      for (final match in RegExp(
        r'<dcterms:subject>[\s\S]*?<rdf:value>([\s\S]*?)</rdf:value>',
      ).allMatches(rdf))
        decodeHtmlEntities(match[1]!).split(' -- ').first.trim(),
      for (final match in RegExp(
        r'<pgterms:bookshelf>[\s\S]*?<rdf:value>([\s\S]*?)</rdf:value>',
      ).allMatches(rdf))
        decodeHtmlEntities(match[1]!).replaceFirst('Category: ', '').trim(),
    }.where((subject) => subject.isNotEmpty).take(10).toList();
    return book.copyWith(
      description: summary == null
          ? null
          : decodeHtmlEntities(summary)
                .replaceFirst(
                  RegExp(
                    r'\s*\(This is an automatically generated summary\.\)',
                  ),
                  '',
                )
                .trim(),
      subjects: subjects.isEmpty ? null : subjects,
    );
  }
}
