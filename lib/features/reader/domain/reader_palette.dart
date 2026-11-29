import 'package:flutter/material.dart';

import '../../../design/brutal_theme.dart';
import '../../../providers/settings_providers.dart';

/// Colours for the reader surface. They must match `THEMES` in
/// assets/reader/reader.js so Flutter chrome blends into the page.
class ReaderPalette {
  const ReaderPalette({
    required this.background,
    required this.foreground,
    required this.muted,
    required this.panel,
    required this.isDark,
  });

  factory ReaderPalette.of(ReaderTheme theme) => switch (theme) {
    ReaderTheme.light => const ReaderPalette(
      background: Color(0xFFF7F4EE),
      foreground: Color(0xFF2B2B2B),
      muted: Color(0xFF8A857C),
      panel: Color(0xFFFFFDF9),
      isDark: false,
    ),
    ReaderTheme.sepia => const ReaderPalette(
      background: Color(0xFFF1E7D0),
      foreground: Color(0xFF4A3B2A),
      muted: Color(0xFF8E7B62),
      panel: Color(0xFFF8F0DE),
      isDark: false,
    ),
    ReaderTheme.dark => const ReaderPalette(
      background: Color(0xFF1C1B19),
      foreground: Color(0xFFDAD5CB),
      muted: Color(0xFF8C877E),
      panel: Color(0xFF262522),
      isDark: true,
    ),
    // Bookmunity Plus page colours.
    ReaderTheme.paper => const ReaderPalette(
      background: Color(0xFFFDFDFB),
      foreground: Color(0xFF1F1F1F),
      muted: Color(0xFF85837E),
      panel: Color(0xFFFFFFFF),
      isDark: false,
    ),
    ReaderTheme.sage => const ReaderPalette(
      background: Color(0xFFE4EBDD),
      foreground: Color(0xFF2F3B2C),
      muted: Color(0xFF6E7D68),
      panel: Color(0xFFEDF2E8),
      isDark: false,
    ),
    ReaderTheme.dusk => const ReaderPalette(
      background: Color(0xFF262B35),
      foreground: Color(0xFFD6DBE4),
      muted: Color(0xFF8A93A3),
      panel: Color(0xFF2E3440),
      isDark: true,
    ),
    ReaderTheme.night => const ReaderPalette(
      background: Color(0xFF000000),
      foreground: Color(0xFFBDB8AE),
      muted: Color(0xFF7A766F),
      panel: Color(0xFF141414),
      isDark: true,
    ),
  };

  final Color background;
  final Color foreground;
  final Color muted;
  final Color panel;
  final bool isDark;

  /// Theme for everything drawn over the page: toolbars, the dictionary
  /// preview, sheets and dialogs. It is built for the page's own
  /// brightness, not the app's, so a light page on a phone in dark mode
  /// does not get the app's light text (that made meanings unreadable).
  ThemeData theme() {
    final base = brutalTheme(dark: isDark);
    return base.copyWith(
      colorScheme: base.colorScheme.copyWith(
        surfaceContainerLowest: panel,
        surfaceContainerLow: panel,
        surfaceContainer: panel,
        surfaceContainerHigh: panel,
        onSurface: foreground,
        onSurfaceVariant: muted,
      ),
      textTheme: base.textTheme
          .apply(bodyColor: foreground, displayColor: foreground)
          .copyWith(
            bodySmall: base.textTheme.bodySmall?.copyWith(color: muted),
            labelMedium: base.textTheme.labelMedium?.copyWith(color: muted),
            labelSmall: base.textTheme.labelSmall?.copyWith(color: muted),
          ),
      iconTheme: IconThemeData(color: foreground),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: panel,
        modalBackgroundColor: panel,
      ),
      dialogTheme: base.dialogTheme.copyWith(backgroundColor: panel),
    );
  }
}

/// Highlight swatches. Index is persisted in `Highlights.color` and must
/// match `HIGHLIGHT_COLORS` in reader.js.
const highlightSwatches = <Color>[
  Color(0xFFF2D16B),
  Color(0xFF9CCB9E),
  Color(0xFF9DB9E0),
  Color(0xFFE8A9C4),
];

const highlightSwatchNames = ['Yellow', 'Green', 'Blue', 'Pink'];

Color highlightSwatch(int index) =>
    highlightSwatches[index.clamp(0, highlightSwatches.length - 1)];
