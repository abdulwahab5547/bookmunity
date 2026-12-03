import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/covers/cover_lookup.dart';
import '../../../core/db/app_database.dart';
import '../../../core/import/import_storage.dart';
import '../../../design/brutal_theme.dart';
import '../../../design/brutal_widgets.dart';
import '../../../providers/app_providers.dart';
import '../../book_detail/presentation/book_detail_screen.dart';
import '../../plus/data/pdf_allowance.dart';
import '../../plus/presentation/paywall_screen.dart';
import '../../reader/presentation/reader_screen.dart';
import '../../social/data/social_providers.dart';
import '../data/discover_models.dart';
import '../data/discover_providers.dart';
import '../data/modern_books_catalog.dart';

/// A modern book has no free file. The reader can put it on a shelf (to
/// rate, review and post about it), import a copy they own, or get it
/// from a store or Open Library's lending library.
class ModernBookPanel extends ConsumerStatefulWidget {
  const ModernBookPanel({required this.book, super.key});

  final DiscoverBook book;

  @override
  ConsumerState<ModernBookPanel> createState() => _ModernBookPanelState();
}

class _ModernBookPanelState extends ConsumerState<ModernBookPanel> {
  var busy = false;

  DiscoverBook get book => widget.book;

  /// The library row for this book, created on the Want to Read shelf
  /// when there is none.
  Future<Book> _shelve() async {
    final owned = ref.read(libraryIndexProvider).find(book);
    if (owned != null) return owned;
    final database = await ref.read(databaseProvider.future);
    final author = book.authors.isEmpty ? '' : book.authors.first;
    final id = await database.addBook(
      BooksCompanion.insert(
        title: book.title,
        author: Value(author.isEmpty ? 'UNKNOWN' : author),
        bookKey: Value(modernBookKey(book)),
        addedAt: DateTime.now(),
        coverUrl: Value(switch (book.coverUrl) {
          final url? when isWebCover(url) => url,
          _ => null,
        }),
      ),
    );
    final row = (await database.findBookById(id))!;
    // Tells friends in the background; the shelf does not wait for it.
    unawaited(ref.read(socialActivityProvider).bookShelved(row));
    return row;
  }

  Future<void> _run(Future<String?> Function() action) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    try {
      final message = await action();
      if (message != null) {
        messenger.showSnackBar(SnackBar(content: Text(message)));
      }
    } on FormatException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('That did not work: $error')),
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String?> _addToShelf() async {
    await _shelve();
    return 'Added to Want to Read.';
  }

  /// Picks the reader's own EPUB or PDF and attaches it to the book, so
  /// it keeps this title, author and cover.
  Future<String?> _importCopy() async {
    final service = await ref.read(importServiceProvider.future);
    final files = await service.pickFiles();
    final file = files.firstOrNull;
    if (file == null || !mounted) return null;
    final pdf = file.name.toLowerCase().endsWith('.pdf');
    if (pdf && !canImportPdf(ref)) {
      final unlocked = await showPlusPaywall(
        context,
        reason:
            'You have converted ${PdfAllowance.freePerMonth} PDFs this month. '
            'Plus gives you unlimited PDF imports.',
      );
      if (!unlocked) return null;
    }
    final row = await _shelve();
    final result = await service.reattachBytes(
      row,
      await readPlatformFile(file),
      filename: file.name,
    );
    if (pdf && !result.duplicate && mounted) recordPdfImport(ref);
    if (result.duplicate) {
      return 'That file is already in your library as “${result.title}”.';
    }
    return 'Ready to read.';
  }

  Future<void> _open(Uri url) async {
    final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not open $url')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final owned = ref.watch(libraryIndexProvider).find(book);
    final hasFile = owned?.filePath != null;

    Widget button(
      String label,
      IconData icon,
      VoidCallback? onPressed, {
      bool primary = false,
    }) => SizedBox(
      width: double.infinity,
      child: BrutalPressable(
        onPressed: onPressed,
        backgroundColor: primary
            ? BrutalColors.blue
            : theme.colorScheme.surface,
        foregroundColor: primary ? Colors.white : theme.colorScheme.onSurface,
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 8),
            Flexible(child: Text(label)),
          ],
        ),
      ),
    );

    final status = switch (owned) {
      null => (
        'Not free to download',
        'This book is under copyright. Add it to your shelves to rate and '
            'review it with friends, or import a copy you own (EPUB or PDF).',
      ),
      _ when hasFile => ('In your library', null),
      final Book row => (
        'On your ${_shelfName(row.shelf)} shelf',
        'Import a copy you own (EPUB or PDF) to read it here.',
      ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BrutalCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (owned != null) ...[
                    const Icon(Icons.check_circle, color: BrutalColors.green),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(status.$1, style: theme.textTheme.titleSmall),
                  ),
                ],
              ),
              if (status.$2 != null) ...[
                const SizedBox(height: 6),
                Text(status.$2!, style: theme.textTheme.bodySmall),
              ],
              const SizedBox(height: 14),
              if (busy)
                const Center(child: CircularProgressIndicator(strokeWidth: 2))
              else if (owned != null && hasFile)
                button(
                  'Read now',
                  Icons.menu_book,
                  () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ReaderScreen(book: owned),
                    ),
                  ),
                  primary: true,
                )
              else ...[
                if (owned == null) ...[
                  button(
                    'Add to Want to Read',
                    Icons.bookmark_add_outlined,
                    () => _run(_addToShelf),
                    primary: true,
                  ),
                  const SizedBox(height: 10),
                ],
                button(
                  'Import your copy',
                  Icons.upload_file,
                  () => _run(_importCopy),
                  primary: owned != null,
                ),
              ],
              if (owned != null && !busy) ...[
                const SizedBox(height: 4),
                Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BookDetailScreen(book: owned),
                      ),
                    ),
                    child: const Text('Rate, review or change shelf'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        const SectionLabel('Get this book'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final link in ModernBooksCatalog.storeLinks(book))
              BrutalChip(label: link.label, onPressed: () => _open(link.url)),
          ],
        ),
      ],
    );
  }

  static String _shelfName(String shelf) => switch (shelf) {
    'currentlyReading' => 'Currently Reading',
    'finished' => 'Finished',
    _ => 'Want to Read',
  };
}

/// The library key for a modern book: the same title and author slug the
/// library matches Discover books with.
String modernBookKey(DiscoverBook book) {
  final author = book.authors.isEmpty ? 'UNKNOWN AUTHOR' : book.authors.first;
  return '${bookKeySlug(book.title)}|${bookKeySlug(author)}';
}
