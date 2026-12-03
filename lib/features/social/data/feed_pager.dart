/// One page fetched from a single source, newest first.
class SourcePage<T> {
  const SourcePage(this.items, {required this.exhausted});

  final List<T> items;

  /// True when the source has nothing after these items.
  final bool exhausted;
}

/// A newest-first stream of items fetched page by page (e.g. one Firestore
/// query with a cursor).
abstract class PagedSource<T> {
  /// The next [count] items after the last ones returned.
  Future<SourcePage<T>> fetch(int count);
}

/// Merges several newest-first [PagedSource]s into one newest-first feed.
///
/// Needed because the Friends feed runs one query per small group of
/// authors (see `CommunityLimits.friendsPerFeedQuery`). Each source keeps a buffer
/// of fetched-but-unshown items; a page takes the newest items across all
/// buffers, refilling a buffer only when it runs low, so nothing is skipped
/// or shown twice.
///
/// Items rejected by [where] (blocked readers, reported posts) are skipped
/// and the page keeps filling from the sources, so a page is still [count]
/// items long while more exist. At most [maxSkipped] items are skipped per
/// page, so a feed made only of hidden items cannot read a whole collection
/// in one go; [hasMore] stays true and the next page carries on.
class MergedPager<T> {
  MergedPager(
    List<PagedSource<T>> sources, {
    required this.timeOf,
    this.where,
    this.maxSkipped = 150,
  }) : _sources = [for (final source in sources) _Buffered(source)];

  final List<_Buffered<T>> _sources;

  /// Sort key (newest first). Items without a time sort as "now".
  final DateTime? Function(T item) timeOf;

  /// Which items to show; null shows everything. Read for every item, so it
  /// may change between pages (e.g. after blocking someone).
  bool Function(T item)? where;

  final int maxSkipped;

  bool get hasMore => _sources.any((s) => s.buffer.isNotEmpty || !s.exhausted);

  Future<List<T>> next(int count) async {
    final now = DateTime.now();
    final page = <T>[];
    var skipped = 0;
    while (page.length < count && skipped < maxSkipped) {
      // Every source must show its next item before we can tell which is
      // newest; refill the empty ones (in parallel).
      await Future.wait([
        for (final source in _sources)
          if (!source.exhausted && source.buffer.isEmpty) source.fill(count),
      ]);
      _Buffered<T>? best;
      for (final source in _sources) {
        if (source.buffer.isEmpty) continue;
        if (best == null ||
            (timeOf(source.buffer.first) ?? now).isAfter(
              timeOf(best.buffer.first) ?? now,
            )) {
          best = source;
        }
      }
      if (best == null) break;
      final item = best.buffer.removeAt(0);
      if (where?.call(item) ?? true) {
        page.add(item);
      } else {
        skipped++;
      }
    }
    return page;
  }
}

class _Buffered<T> {
  _Buffered(this.source);

  final PagedSource<T> source;
  final List<T> buffer = [];
  bool exhausted = false;

  Future<void> fill(int count) async {
    final page = await source.fetch(count);
    buffer.addAll(page.items);
    // An empty page also means the end, whatever the source claims.
    exhausted = page.exhausted || page.items.isEmpty;
  }
}

/// A source that switches to [fallback] when [primary] fails with an error
/// that [fallsBackOn] accepts, e.g. a Friends feed query the rules refuse:
/// the fallback (that group's public posts) keeps the feed working instead
/// of failing it as a whole. Other errors are rethrown.
///
/// [fallback] is built when needed and continues after the last item the
/// primary returned, so nothing is shown twice or out of order.
class FallbackSource<T> implements PagedSource<T> {
  FallbackSource({
    required this.primary,
    required this.fallback,
    required this.fallsBackOn,
    this.onFallBack,
  });

  final PagedSource<T> primary;
  final PagedSource<T> Function() fallback;
  final bool Function(Object error) fallsBackOn;

  /// Called once, when the fallback takes over (for logging).
  final void Function(Object error)? onFallBack;

  PagedSource<T>? _fallback;

  bool get fellBack => _fallback != null;

  @override
  Future<SourcePage<T>> fetch(int count) async {
    final active = _fallback;
    if (active != null) return active.fetch(count);
    try {
      return await primary.fetch(count);
    } catch (error) {
      if (!fallsBackOn(error)) rethrow;
      onFallBack?.call(error);
      return (_fallback = fallback()).fetch(count);
    }
  }
}

/// Splits [values] into lists of at most [size].
List<List<T>> chunked<T>(List<T> values, int size) => [
  for (var i = 0; i < values.length; i += size)
    values.sublist(i, i + size > values.length ? values.length : i + size),
];
