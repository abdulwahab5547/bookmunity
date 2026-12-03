import 'discover_catalog.dart';
import 'discover_http.dart';
import 'discover_models.dart';
import 'open_library_catalog.dart';

/// Current books (Harari, Atomic Habits, new fiction) from Open Library's
/// full catalogue. They are under copyright, so there is nothing to
/// download: readers shelve, rate and talk about them, import their own
/// copy (EPUB or PDF), or follow a link to a store or to Open Library's
/// lending library.
///
/// Free scans (`ebook_access: public`) are left out; the Open Library
/// source already offers them as downloads.
class ModernBooksCatalog implements DiscoverCatalog {
  ModernBooksCatalog(this.http);

  final DiscoverHttp http;

  static const base = 'https://openlibrary.org';
  static const pageSize = 24;

  static const trending = DiscoverShelf('trending', 'Trending');

  static const _fields =
      'key,title,author_name,first_publish_year,cover_i,ebook_access,'
      'subject,language,readinglog_count';

  /// Shelves of books published since 2000, most read first.
  static const _subjects = {
    'Fiction': 'fiction',
    'Thrillers': 'thrillers',
    'Fantasy': 'fantasy',
    'Romance': 'romance',
    'Science fiction': 'science_fiction',
    'Self-help': 'self-help',
    'Business': 'business',
    'Psychology': 'psychology',
    'History': 'history',
    'Science': 'science',
    'Biography': 'biography',
  };

  @override
  DiscoverSource get source => DiscoverSource.modern;

  @override
  List<DiscoverShelf> get shelves => [
    trending,
    for (final entry in _subjects.entries)
      DiscoverShelf('subject:${entry.value}', entry.key),
  ];

  @override
  Future<DiscoverPage> browse(DiscoverShelf shelf, {int page = 1}) async {
    if (shelf == trending) {
      final url = Uri.parse(
        '$base/trending/weekly.json',
      ).replace(queryParameters: {'limit': '$pageSize', 'page': '$page'});
      final json = await http.getJson(url);
      return parseDocs(
        (json as Map<String, dynamic>)['works'],
        hasMore: page < 5,
      );
    }
    final subject = shelf.id.substring('subject:'.length);
    return _search(
      'subject_key:$subject AND first_publish_year:[2000 TO *] '
      'AND language:eng',
      page,
      sort: 'readinglog',
    );
  }

  @override
  Future<DiscoverPage> search(String query, {int page = 1}) {
    final words = OpenLibraryCatalog.sanitizeQuery(query);
    if (words.isEmpty) return Future.value(DiscoverPage.empty);
    return _search(words, page);
  }

  Future<DiscoverPage> _search(String q, int page, {String? sort}) async {
    final url = Uri.parse('$base/search.json').replace(
      queryParameters: {
        'q': q,
        'fields': _fields,
        'limit': '$pageSize',
        'page': '$page',
        'sort': ?sort,
      },
    );
    final json = await http.getJson(url);
    final map = json as Map<String, dynamic>;
    final found = map['numFound'];
    return parseDocs(
      map['docs'],
      hasMore: found is int && page * pageSize < found,
    );
  }

  static DiscoverPage parseDocs(Object? docs, {bool hasMore = false}) {
    final books = <DiscoverBook>[];
    for (final doc in (docs as List? ?? const []).whereType<Map>()) {
      final book = parseDoc(doc);
      if (book != null) books.add(book);
    }
    return DiscoverPage(books: books, hasMore: hasMore && books.isNotEmpty);
  }

  static DiscoverBook? parseDoc(Map doc) {
    final key = doc['key'];
    final title = doc['title'];
    if (key is! String || !key.startsWith('/works/') || title is! String) {
      return null;
    }
    // Free to download: listed by the Open Library source instead.
    if (doc['ebook_access'] == 'public') return null;
    final authors = (doc['author_name'] as List? ?? const [])
        .whereType<String>()
        .take(3)
        .toList();
    final cover = doc['cover_i'];
    final year = doc['first_publish_year'];
    final readers = doc['readinglog_count'];
    return DiscoverBook(
      source: DiscoverSource.modern,
      id: key,
      title: title.trim(),
      authors: authors,
      coverUrl: cover is int && cover > 0
          ? 'https://covers.openlibrary.org/b/id/$cover-M.jpg'
          : null,
      subjects: (doc['subject'] as List? ?? const [])
          .whereType<String>()
          .take(8)
          .toList(),
      year: year is int ? year : null,
      popularity: readers is int ? readers : null,
      pageUrl: '$base$key',
      borrowable: doc['ebook_access'] == 'borrowable',
    );
  }

  /// Adds the description and subjects from the work record.
  @override
  Future<DiscoverBook> details(DiscoverBook book) async {
    final json = await http.getJson(Uri.parse('$base${book.id}.json'));
    if (json is! Map) return book;
    final description = switch (json['description']) {
      final String text => text,
      {'value': final String text} => text,
      _ => null,
    };
    final subjects = (json['subjects'] as List? ?? const [])
        .whereType<String>()
        .take(10)
        .toList();
    return book.copyWith(
      description: description == null ? null : cleanDescription(description),
      subjects: subjects.isEmpty ? null : subjects,
    );
  }

  /// Open Library descriptions are Markdown-ish: drops link lists and
  /// "([source][1])" notes that read badly as plain text.
  static String cleanDescription(String text) => text
      .split(RegExp(r'\n-{3,}\n'))
      .first
      .replaceAll(RegExp(r'\(\[[^\]]*\]\[\d+\]\)'), '')
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\[\d+\]'), (m) => m[1]!)
      .replaceAll(RegExp(r'^\s*\[\d+\]:.*$', multiLine: true), '')
      .trim();

  /// Links where a reader can get the book.
  static List<({String label, Uri url})> storeLinks(DiscoverBook book) {
    final terms = [book.title, ...book.authors.take(1)].join(' ');
    return [
      (
        label: 'Google Play Books',
        url: Uri.https('play.google.com', '/store/search', {
          'q': terms,
          'c': 'books',
        }),
      ),
      (
        label: 'Amazon',
        url: Uri.https('www.amazon.com', '/s', {'k': terms, 'i': 'stripbooks'}),
      ),
      if (book.pageUrl != null)
        (
          label: book.borrowable ? 'Borrow at Open Library' : 'Open Library',
          url: Uri.parse(book.pageUrl!),
        ),
    ];
  }
}
