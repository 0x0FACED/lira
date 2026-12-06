import 'package:epub_engine/epub_engine.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../l10n/app_localizations.dart';

/// The passive page number shared by the reader and its settings preview.
class ReaderPageFolio extends StatelessWidget {
  const ReaderPageFolio({
    super.key,
    required this.current,
    required this.total,
    required this.alignment,
    required this.style,
    this.approximate = false,
    this.paper,
  });

  final int current;
  final int total;
  final ReaderPageNumberAlignment alignment;
  final TextStyle style;
  final bool approximate;
  final Color? paper;

  static double extent(BuildContext context, TextStyle style) =>
      (MediaQuery.textScalerOf(context).scale(style.fontSize ?? 12) *
              (style.height ?? 1.5))
          .ceilToDouble() +
      2 * AppSpacing.xs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final label = Text(
      '${approximate ? '≈' : ''}$current/$total',
      key: const ValueKey('reader-page-number'),
      style: style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      semanticsLabel: approximate
          ? l10n.readerEstimatedPageNumberOf(current, total)
          : l10n.readerPageNumberOf(current, total),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return IgnorePointer(
      child: SafeArea(
        top: false,
        bottom: false,
        minimum: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayout.contentMaxWidth,
            ),
            child: Align(
              alignment: switch (alignment) {
                ReaderPageNumberAlignment.left => Alignment.centerLeft,
                ReaderPageNumberAlignment.center => Alignment.center,
                ReaderPageNumberAlignment.right => Alignment.centerRight,
              },
              child: paper == null
                  ? label
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        color: paper,
                        borderRadius: BorderRadius.circular(AppSpacing.xs),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        child: label,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
