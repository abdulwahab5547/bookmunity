import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../design/brutal_widgets.dart';

/// The pages of the PDF a book was converted from, exactly as printed. A
/// safety net for pages the conversion got wrong (tables, formulas,
/// unusual fonts).
class OriginalPdfScreen extends StatelessWidget {
  const OriginalPdfScreen({required this.path, required this.title, super.key});

  final String path;
  final String title;

  static final Future<void> _initialized = pdfrxFlutterInitialize();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: BrutalAppBar(title: 'Original pages'),
      body: FutureBuilder<void>(
        future: _initialized,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          return PdfViewer.file(
            path,
            params: PdfViewerParams(
              backgroundColor: Theme.of(context).colorScheme.surface,
              errorBannerBuilder: (context, error, stackTrace, documentRef) =>
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'The original PDF of “$title” could not be opened.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
            ),
          );
        },
      ),
    );
  }
}

/// Tells the reader once, the first time they open a book converted from
/// PDF, that the original pages are a tap away.
Future<bool> shouldExplainOriginalPdf() async {
  const key = 'original_pdf_explained';
  final preferences = await SharedPreferences.getInstance();
  if (preferences.getBool(key) ?? false) return false;
  await preferences.setBool(key, true);
  return true;
}
