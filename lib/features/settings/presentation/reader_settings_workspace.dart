import 'dart:async';
import 'dart:math' as math;

import 'package:epub_engine/epub_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/app_components.dart';
import '../../../l10n/app_localizations.dart';
import '../../reader/presentation/reader_page_folio.dart';
import '../data/settings_provider.dart';
import 'reader_page_dimming.dart';
import 'settings_panel.dart';

/// Keeps the live reader mounted while settings or the sample are visible.
class ReaderSettingsWorkspace extends StatefulWidget {
  const ReaderSettingsWorkspace({
    super.key,
    required this.isOpen,
    required this.onOpen,
    required this.onClose,
    required this.child,
    this.previewOnly = false,
  });

  final bool isOpen;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final Widget child;
  final bool previewOnly;

  @override
  State<ReaderSettingsWorkspace> createState() =>
      _ReaderSettingsWorkspaceState();
}

class _ReaderSettingsWorkspaceState extends State<ReaderSettingsWorkspace> {
  bool _sampleSelected = false;
  bool _sampleOpened = false;
  bool _panelMounted = false;
  bool _panelVisible = false;
  final _bookStorage = PageStorageBucket();
  final _sampleStorage = PageStorageBucket();

  @override
  void initState() {
    super.initState();
    if (widget.isOpen) _mountPanel();
  }

  @override
  void didUpdateWidget(covariant ReaderSettingsWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isOpen == widget.isOpen) return;
    if (widget.isOpen && !_panelMounted) {
      _mountPanel();
    } else {
      _panelVisible = widget.isOpen;
    }
  }

  void _mountPanel() {
    _panelMounted = true;
    // The first frame puts the new panel offscreen; the next slides it in.
    // While reading before first use, there is no settings subtree to lay out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.isOpen && !_panelVisible) {
        setState(() => _panelVisible = true);
      }
    });
  }

  void _backToBook() {
    if (widget.isOpen) {
      widget.onClose();
    } else if (_sampleSelected && !widget.previewOnly) {
      setState(() => _sampleSelected = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final sampleVisible = widget.previewOnly || _sampleSelected;
    if (sampleVisible) _sampleOpened = true;

    return CallbackShortcuts(
      bindings: {
        if (widget.isOpen || (_sampleSelected && !widget.previewOnly))
          const SingleActivator(LogicalKeyboardKey.escape): _backToBook,
      },
      child: PopScope(
        canPop: !widget.isOpen && (widget.previewOnly || !_sampleSelected),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _backToBook();
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final sideBySide =
                constraints.maxWidth >= 760 && constraints.maxHeight >= 500;
            final panelWidth = (constraints.maxWidth * 0.38).clamp(
              320.0,
              400.0,
            );
            final keyboardInset = MediaQuery.viewInsetsOf(
              context,
            ).bottom.clamp(0.0, constraints.maxHeight).toDouble();
            final panelHeight = math.max(
              0.0,
              math.min(
                math.min(
                  constraints.maxHeight * 0.52,
                  constraints.maxHeight - 160,
                ),
                constraints.maxHeight - keyboardInset,
              ),
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  top: 0,
                  bottom: 0,
                  // Reflow once per open/close, never on each animation frame.
                  left: widget.isOpen && sideBySide ? panelWidth : 0,
                  right: 0,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Offstage(
                        offstage: sampleVisible,
                        child: TickerMode(
                          enabled: !sampleVisible,
                          child: PageStorage(
                            bucket: _bookStorage,
                            child: widget.child,
                          ),
                        ),
                      ),
                      if (_sampleOpened)
                        Offstage(
                          offstage: !sampleVisible,
                          child: TickerMode(
                            enabled: sampleVisible,
                            child: PageStorage(
                              bucket: _sampleStorage,
                              child: Padding(
                                padding: EdgeInsets.only(
                                  top: !widget.previewOnly && !widget.isOpen
                                      ? AppLayout.minTouchTarget +
                                            AppSpacing.sm * 2
                                      : 0,
                                ),
                                child: const _ReaderSample(),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (sampleVisible && !widget.isOpen && !widget.previewOnly)
                  Positioned(
                    key: const ValueKey('reader-preview-actions'),
                    top: 0,
                    right: 0,
                    child: SafeArea(
                      minimum: const EdgeInsets.all(AppSpacing.sm),
                      child: AppSurface(
                        padding: EdgeInsets.zero,
                        radius: AppRadius.sm,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: Semantics(
                                label: l10n.readerCurrentBook,
                                child: const Icon(Icons.arrow_back),
                              ),
                              onPressed: _backToBook,
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            IconButton(
                              icon: Semantics(
                                label: l10n.readerSettings,
                                child: const Icon(Icons.settings),
                              ),
                              onPressed: widget.onOpen,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_panelMounted)
                  Positioned(
                    key: const ValueKey('reader-settings-position'),
                    top: sideBySide ? 0 : null,
                    bottom: keyboardInset,
                    left: 0,
                    right: sideBySide ? null : 0,
                    width: sideBySide ? panelWidth : null,
                    height: sideBySide ? null : panelHeight,
                    child: IgnorePointer(
                      ignoring: !widget.isOpen,
                      child: ExcludeFocus(
                        excluding: !widget.isOpen,
                        child: ExcludeSemantics(
                          excluding: !widget.isOpen,
                          child: AnimatedSlide(
                            duration: AppMotion.duration(
                              context,
                              widget.isOpen ? AppMotion.slow : AppMotion.normal,
                            ),
                            curve: widget.isOpen
                                ? AppMotion.curve
                                : Curves.easeInCubic,
                            offset: _panelVisible
                                ? Offset.zero
                                : sideBySide
                                ? const Offset(-1, 0)
                                : const Offset(0, 1),
                            child: Material(
                              key: const ValueKey('reader-settings-surface'),
                              color: colors.surface,
                              surfaceTintColor: Colors.transparent,
                              elevation: 0,
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                borderRadius: sideBySide
                                    ? BorderRadius.zero
                                    : const BorderRadius.vertical(
                                        top: Radius.circular(AppRadius.sm),
                                      ),
                              ),
                              child: SafeArea(
                                right: !sideBySide,
                                top: sideBySide,
                                child: SingleChildScrollView(
                                  key: const PageStorageKey(
                                    'reader-settings-scroll',
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Padding(
                                        padding:
                                            const EdgeInsetsDirectional.fromSTEB(
                                              AppSpacing.md,
                                              AppSpacing.xs,
                                              AppSpacing.xs,
                                              0,
                                            ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                widget.previewOnly
                                                    ? l10n.readerPreviewTitle
                                                    : l10n.readerSettings,
                                                style: Theme.of(
                                                  context,
                                                ).textTheme.titleLarge,
                                              ),
                                            ),
                                            IconButton(
                                              icon: Semantics(
                                                label: l10n.readerCloseSettings,
                                                child: const Icon(Icons.close),
                                              ),
                                              onPressed: widget.onClose,
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (!widget.previewOnly)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: AppSpacing.md,
                                          ),
                                          child: SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: SegmentedButton<bool>(
                                              showSelectedIcon: false,
                                              segments: [
                                                ButtonSegment(
                                                  value: false,
                                                  label: Text(
                                                    l10n.readerCurrentBook,
                                                  ),
                                                ),
                                                ButtonSegment(
                                                  value: true,
                                                  label: Text(
                                                    l10n.readerPreviewBook,
                                                  ),
                                                ),
                                              ],
                                              selected: {_sampleSelected},
                                              onSelectionChanged: (value) =>
                                                  setState(
                                                    () => _sampleSelected =
                                                        value.single,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      const SettingsPanel(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class ReaderCustomizationScreen extends ConsumerStatefulWidget {
  const ReaderCustomizationScreen({super.key});

  @override
  ConsumerState<ReaderCustomizationScreen> createState() =>
      _ReaderCustomizationScreenState();
}

class _ReaderCustomizationScreenState
    extends ConsumerState<ReaderCustomizationScreen> {
  bool _settingsOpen = true;

  void _closeSettings() {
    setState(() => _settingsOpen = false);
    unawaited(
      ref
          .read(readerSettingsProvider.notifier)
          .flush()
          .catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        leading: Navigator.canPop(context)
            ? MergeSemantics(
                child: Semantics(
                  label: MaterialLocalizations.of(context).backButtonTooltip,
                  child: const BackButton(),
                ),
              )
            : null,
        title: Text(l10n.readerCustomize),
        actions: [
          if (!_settingsOpen)
            IconButton(
              icon: Semantics(
                label: l10n.readerSettings,
                child: const Icon(Icons.settings),
              ),
              onPressed: () => setState(() => _settingsOpen = true),
            ),
        ],
      ),
      body: ReaderSettingsWorkspace(
        isOpen: _settingsOpen,
        previewOnly: true,
        onOpen: () => setState(() => _settingsOpen = true),
        onClose: _closeSettings,
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _ReaderSample extends ConsumerStatefulWidget {
  const _ReaderSample();

  @override
  ConsumerState<_ReaderSample> createState() => _ReaderSampleState();
}

class _ReaderSampleState extends ConsumerState<_ReaderSample> {
  late final Future<ParsedEpub> _book = _load();
  final _folio = ValueNotifier<({int current, int total})?>(null);

  void _reportFolio(({int current, int total})? folio) => _folio.value = folio;

  @override
  void dispose() {
    _folio.dispose();
    super.dispose();
  }

  Future<ParsedEpub> _load() async {
    final bytes = await rootBundle.load('assets/reader/reading_sample.epub');
    return EpubParser.parse(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(readerSettingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return ColoredBox(
      color: Color(settings.backgroundColor),
      child: FutureBuilder<ParsedEpub>(
        future: _book,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Material(
              color: Theme.of(context).colorScheme.surface,
              child: AppScrollableState(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(
                    l10n.readerPreviewError,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            );
          }
          final book = snapshot.data;
          if (book == null) {
            return Material(
              color: Theme.of(context).colorScheme.surface,
              child: Center(
                child: CircularProgressIndicator(
                  semanticsLabel: l10n.readerPreviewBook,
                ),
              ),
            );
          }
          final showFolio =
              settings.showPageNumber &&
              settings.readingMode == ReadingMode.horizontal;
          final theme = Theme.of(context);
          final folioStyle = theme.textTheme.bodySmall!.copyWith(
            color: settings.resolvedTextColor,
          );
          return SafeArea(
            child: ReaderPageDimming(
              brightness: settings.brightness,
              child: Column(
                children: [
                  Expanded(
                    child: EpubNativeView(
                      epub: book,
                      settings: settings,
                      theme: theme,
                      initialLocation: EpubLocation.fromPosition(
                        chapterIndex: l10n.localeName.startsWith('ru') ? 0 : 1,
                        hasExactCharOffset: true,
                      ),
                      onPaginatedPageChanged: showFolio ? _reportFolio : null,
                    ),
                  ),
                  if (showFolio)
                    SizedBox(
                      height: ReaderPageFolio.extent(context, folioStyle),
                      child: ValueListenableBuilder(
                        valueListenable: _folio,
                        builder: (_, folio, _) => folio == null
                            ? const SizedBox.shrink()
                            : ReaderPageFolio(
                                current: folio.current,
                                total: folio.total,
                                alignment: settings.pageNumberAlignment,
                                style: folioStyle,
                              ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
