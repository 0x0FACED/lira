import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        MatrixUtils,
        RenderObject,
        RenderParagraph,
        RenderRepaintBoundary,
        Selectable,
        SelectionRegistrar,
        SelectedContent,
        SelectedContentRange,
        SelectionGeometry,
        SelectionEdgeUpdateEvent,
        SelectionEvent,
        SelectionEventType,
        SelectionResult,
        SelectionStatus,
        ScrollDirection;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import 'epub_parser.dart';
import 'epub_paths.dart';
import 'models/reader_settings.dart';
import 'models/epub_location.dart';
import 'page_curl.dart';
import 'xhtml_parser.dart';
import 'reader_text.dart';

/// A single page of content in horizontal pagination mode.
class _PageInfo {
  final int chapterIndex;
  final int pageIndex;
  final List<ContentElement> elements;
  final bool isChapterStart;

  const _PageInfo({
    required this.chapterIndex,
    required this.pageIndex,
    required this.elements,
    required this.isChapterStart,
  });

  int get charStart => elements.first.charStart;
  int get charEnd => elements.last.charEnd;
}

class _VisiblePagination {
  final List<_PageInfo> pages;
  final (Size, EdgeInsets) geometry;
  final bool dualPage;

  const _VisiblePagination(this.pages, this.geometry, this.dualPage);
}

class _PaginationWork {
  final (Size, EdgeInsets) geometry;
  final List<int> chapters;
  final List<_PageInfo> pages = [];
  final Set<int> completedChapters = {};
  final Map<int, Iterator<_PageInfo>> iterators = {};
  final Map<int, int> renderedCounts = {};
  final Map<int, int> pageCounts = {};
  Iterator<_PageInfo>? countIterator;
  int? countChapter;
  List<ContentElement>? countElements;
  int countedPages = 0;
  int nextCountChapter = 0;
  List<int>? pageOffsets;

  _PaginationWork(this.geometry, int chapterCount, int firstChapter)
    : chapters = [
        if (chapterCount > 0) firstChapter,
        for (var chapter = 0; chapter < chapterCount; chapter++)
          if (chapter != firstChapter) chapter,
      ];

  bool get isComplete => chapters.isEmpty;

  void prioritize(int chapter) {
    final index = chapters.indexOf(chapter);
    if (index <= 0) return;
    chapters.removeAt(index);
    chapters.insert(0, chapter);
  }
}

/// A navigation/reflow seed stays fixed while the user scrolls. In particular,
/// clearing the pending restore must not change the positioned list's indices.
class _VerticalLayout {
  final int generation;
  final int chapterIndex;
  final List<List<ContentElement>> parts;
  final int initialIndex;
  final double initialOffset;

  _VerticalLayout({
    required this.generation,
    required this.chapterIndex,
    required this.parts,
    required this.initialIndex,
    required this.initialOffset,
  });
}

class _VerticalViewport extends StatefulWidget {
  const _VerticalViewport({
    super.key,
    required this.layout,
    required this.padding,
    required this.itemCount,
    required this.itemBuilder,
  });

  final _VerticalLayout layout;
  final EdgeInsets padding;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_VerticalViewport> createState() => _VerticalViewportState();
}

class _VerticalViewportState extends State<_VerticalViewport> {
  static const _center = ValueKey('epub-reading-position');
  late final _scroll = ScrollController(
    initialScrollOffset: widget.layout.initialOffset,
    keepScrollOffset: false,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final initial = widget.layout.initialIndex;
    final padding = widget.padding;
    // The center fixes the saved item without estimating the height of any
    // earlier chapter. Keep just a few lines around the viewport shaped.
    return CustomScrollView(
      controller: _scroll,
      primary: false,
      center: _center,
      cacheExtent: 128,
      semanticChildCount: widget.itemCount,
      slivers: [
        if (initial > 0)
          SliverPadding(
            padding: padding.copyWith(bottom: 0),
            sliver: SliverList.builder(
              itemCount: initial,
              itemBuilder: (context, index) => IndexedSemantics(
                index: initial - 1 - index,
                child: widget.itemBuilder(context, initial - 1 - index),
              ),
              addSemanticIndexes: false,
            ),
          ),
        SliverPadding(
          key: _center,
          padding: initial == 0 ? padding : padding.copyWith(top: 0),
          sliver: SliverList.builder(
            itemCount: widget.itemCount - initial,
            itemBuilder: (context, index) => IndexedSemantics(
              index: initial + index,
              child: widget.itemBuilder(context, initial + index),
            ),
            addSemanticIndexes: false,
          ),
        ),
      ],
    );
  }
}

class _TableLayout {
  final double width;
  final double imageExtent;
  final List<double> rowOffsets;

  const _TableLayout(this.width, this.imageExtent, this.rowOffsets);

  double get height => rowOffsets.last;
}

/// Positioned cells still copy/select in XHTML order, not geometric order.
class _SourceOrderSelectionDelegate extends StaticSelectionContainerDelegate {
  final Map<Selectable, (int, int)> _order = {};
  int _nextOrder = 0;
  final Set<Selectable> _receivedStart = {};
  final Set<Selectable> _receivedEnd = {};
  Offset? _startPosition;
  Offset? _endPosition;
  Selectable? _startTarget;
  Selectable? _endTarget;
  void Function(SelectionEvent event, SelectionResult result)? onSelectionEvent;

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    final result = super.dispatchSelectionEvent(event);
    onSelectionEvent?.call(event, result);
    return result;
  }

  void addAt(Selectable selectable, int offset) {
    _order[selectable] = (offset, _nextOrder++);
    super.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    super.remove(selectable);
    _order.remove(selectable);
    if (identical(_startTarget, selectable)) _startTarget = null;
    if (identical(_endTarget, selectable)) _endTarget = null;
  }

  @override
  Comparator<Selectable> get compareOrder => (a, b) {
    final first = _order[a]!;
    final second = _order[b]!;
    final offsetOrder = first.$1.compareTo(second.$1);
    return offsetOrder != 0 ? offsetOrder : first.$2.compareTo(second.$2);
  };

  Selectable? _targetAt(Offset position) {
    for (final selectable in selectables) {
      final transform = selectable.getTransformTo(null);
      if (selectable.boundingBoxes.any(
        (box) => MatrixUtils.transformRect(transform, box).contains(position),
      )) {
        return selectable;
      }
    }
    return null;
  }

  @override
  void updateLastSelectionEdgeLocation({
    required Offset globalSelectionEdgeLocation,
    required bool forEnd,
  }) {
    super.updateLastSelectionEdgeLocation(
      globalSelectionEdgeLocation: globalSelectionEdgeLocation,
      forEnd: forEnd,
    );
    if (forEnd) {
      _endPosition = globalSelectionEdgeLocation;
      _endTarget = _targetAt(globalSelectionEdgeLocation);
    } else {
      _startPosition = globalSelectionEdgeLocation;
      _startTarget = _targetAt(globalSelectionEdgeLocation);
    }
  }

  SelectionEdgeUpdateEvent _eventForChild(
    Selectable selectable,
    SelectionEdgeUpdateEvent event,
  ) {
    final forEnd = event.type == SelectionEventType.endEdgeUpdate;
    final target = forEnd ? _endTarget : _startTarget;
    if (target == null || identical(target, selectable)) return event;
    final boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return event;
    final bounds = boxes.reduce((a, b) => a.expandToInclude(b));
    // Routing is geometric, but every other fragment's edge is before/after
    // it in XHTML order. Its screen y coordinate need not have that order.
    final local = compareOrder(selectable, target) < 0
        ? bounds.bottomRight + const Offset(1, 1)
        : bounds.topLeft - const Offset(1, 1);
    final global = MatrixUtils.transformPoint(
      selectable.getTransformTo(null),
      local,
    );
    return forEnd
        ? SelectionEdgeUpdateEvent.forEnd(
            globalPosition: global,
            granularity: event.granularity,
          )
        : SelectionEdgeUpdateEvent.forStart(
            globalPosition: global,
            granularity: event.granularity,
          );
  }

  @override
  void didReceiveSelectionEventFor({
    required Selectable selectable,
    bool? forEnd,
  }) {
    super.didReceiveSelectionEventFor(selectable: selectable, forEnd: forEnd);
    if (forEnd != true) _receivedStart.add(selectable);
    if (forEnd != false) _receivedEnd.add(selectable);
  }

  @override
  void clearInternalSelectionStateForSelectable(Selectable selectable) {
    super.clearInternalSelectionStateForSelectable(selectable);
    _receivedStart.remove(selectable);
    _receivedEnd.remove(selectable);
  }

  @override
  void clearInternalSelectionState() {
    super.clearInternalSelectionState();
    _startPosition = _endPosition = null;
    _startTarget = _endTarget = null;
  }

  @override
  void ensureChildUpdated(Selectable selectable) {
    if (_endPosition case final position?) {
      if (_receivedEnd.add(selectable)) {
        final event = SelectionEdgeUpdateEvent.forEnd(globalPosition: position);
        if (currentSelectionEndIndex == -1) handleSelectionEdgeUpdate(event);
        selectable.dispatchSelectionEvent(_eventForChild(selectable, event));
      }
    }
    if (_startPosition case final position?) {
      if (_receivedStart.add(selectable)) {
        final event = SelectionEdgeUpdateEvent.forStart(
          globalPosition: position,
        );
        if (currentSelectionStartIndex == -1) handleSelectionEdgeUpdate(event);
        selectable.dispatchSelectionEvent(_eventForChild(selectable, event));
      }
    }
  }

  @override
  SelectionResult dispatchSelectionEventToChild(
    Selectable selectable,
    SelectionEvent event,
  ) {
    final result = super.dispatchSelectionEventToChild(
      selectable,
      event is SelectionEdgeUpdateEvent
          ? _eventForChild(selectable, event)
          : event,
    );
    if (event is SelectionEdgeUpdateEvent) {
      final target = event.type == SelectionEventType.endEdgeUpdate
          ? _endTarget
          : _startTarget;
      // A caret at the first/last glyph can report previous/next. Geometry
      // already identified its cell; don't route that edge into a neighbor.
      if (identical(target, selectable) && result != SelectionResult.pending) {
        return SelectionResult.end;
      }
    }
    return result;
  }
}

/// Keeps Flutter's selectable geometry in display space, while exposing only
/// original XHTML text and UTF-16 boundaries to copying and selection ranges.
class _SourceTextSelectable implements Selectable {
  final Selectable child;
  final ReaderTextPresentation presentation;

  const _SourceTextSelectable(this.child, this.presentation);

  @override
  SelectionGeometry get value => child.value;
  @override
  void addListener(VoidCallback listener) => child.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => child.removeListener(listener);
  @override
  Matrix4 getTransformTo(RenderObject? ancestor) =>
      child.getTransformTo(ancestor);
  @override
  Size get size => child.size;
  @override
  List<Rect> get boundingBoxes => child.boundingBoxes;
  @override
  int get contentLength => presentation.sourceText.length;
  @override
  void dispose() => child.dispose();
  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) =>
      child.pushHandleLayers(startHandle, endHandle);
  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) =>
      child.dispatchSelectionEvent(event);
  @override
  SelectedContentRange? getSelection() {
    final range = child.getSelection();
    return range == null
        ? null
        : SelectedContentRange(
            startOffset: presentation.toSource(range.startOffset),
            endOffset: presentation.toSource(range.endOffset),
          );
  }

  @override
  SelectedContent? getSelectedContent() {
    final range = getSelection();
    return range == null
        ? null
        : SelectedContent(
            plainText: presentation.sourceText.substring(
              math.min(range.startOffset, range.endOffset),
              math.max(range.startOffset, range.endOffset),
            ),
          );
  }
}

class _SourceOrderRegistrar implements SelectionRegistrar {
  final _SourceOrderSelectionDelegate delegate;
  final int offset;
  final ReaderTextPresentation presentation;
  final Map<Selectable, Selectable> _mapped = Map.identity();

  _SourceOrderRegistrar(this.delegate, this.offset, this.presentation);

  @override
  void add(Selectable selectable) {
    final mapped = _SourceTextSelectable(selectable, presentation);
    _mapped[selectable] = mapped;
    delegate.addAt(mapped, offset);
  }

  @override
  void remove(Selectable selectable) {
    final mapped = _mapped.remove(selectable);
    if (mapped != null) delegate.remove(mapped);
  }
}

class _SelectionScopeData {
  int chapterIndex;
  List<ContentElement> elements;
  final contentKey = GlobalKey();
  final Map<int, GlobalKey> textKeys = {};
  final Map<int, GlobalKey> imageKeys = {};
  final Map<int, GlobalKey> elementKeys = {};
  final Map<int, int> textEnds = {};
  final selectionDelegate = _SourceOrderSelectionDelegate();
  final Map<int, _SourceOrderRegistrar> textRegistrars = {};
  ScrollController? pageScrollController;
  GlobalKey? pageScrollKey;

  _SelectionScopeData({required this.chapterIndex, required this.elements});
}

/// Render keys and selection delegates belong to each mounted chapter/page,
/// independently of other copies in the lazy list or page-turn destination.
class _MountedContentScope extends StatefulWidget {
  final int chapterIndex;
  final List<ContentElement> elements;
  final ValueChanged<_SelectionScopeData> onMount;
  final ValueChanged<_SelectionScopeData> onUnmount;
  final Widget Function(_SelectionScopeData) builder;

  const _MountedContentScope({
    required this.chapterIndex,
    required this.elements,
    required this.onMount,
    required this.onUnmount,
    required this.builder,
  });

  @override
  State<_MountedContentScope> createState() => _MountedContentScopeState();
}

class _MountedContentScopeState extends State<_MountedContentScope> {
  late final _SelectionScopeData scope;

  @override
  void initState() {
    super.initState();
    scope = _SelectionScopeData(
      chapterIndex: widget.chapterIndex,
      elements: widget.elements,
    );
    widget.onMount(scope);
  }

  @override
  void didUpdateWidget(covariant _MountedContentScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterIndex != widget.chapterIndex ||
        !identical(oldWidget.elements, widget.elements)) {
      scope.textKeys.clear();
      scope.elementKeys.clear();
      scope.imageKeys.clear();
      scope.textEnds.clear();
      scope.textRegistrars.clear();
    }
    scope.chapterIndex = widget.chapterIndex;
    scope.elements = widget.elements;
  }

  @override
  void dispose() {
    widget.onUnmount(scope);
    scope.selectionDelegate.dispose();
    scope.pageScrollController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(scope);
}

class _RasterImageData {
  final MemoryImage provider;
  ImageStream? stream;
  ImageStreamListener? listener;
  double? aspectRatio;
  bool resolved = false;
  bool layoutPending = false;

  _RasterImageData(Uint8List bytes)
    : provider = MemoryImage(bytes),
      aspectRatio = _headerAspectRatio(bytes);

  // Read only headers: page geometry must not wait for asynchronous decoding of
  // images already encountered by the pagination lookahead.
  static double? _headerAspectRatio(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    double? ratio(int width, int height) =>
        width > 0 && height > 0 ? width / height : null;
    if (bytes.length >= 24 &&
        data.getUint32(0) == 0x89504e47 &&
        data.getUint32(4) == 0x0d0a1a0a &&
        data.getUint32(12) == 0x49484452) {
      return ratio(data.getUint32(16), data.getUint32(20));
    }
    if (bytes.length >= 10 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return ratio(
        data.getUint16(6, Endian.little),
        data.getUint16(8, Endian.little),
      );
    }
    if (bytes.length >= 30 &&
        data.getUint32(0) == 0x52494646 &&
        data.getUint32(8) == 0x57454250) {
      final kind = data.getUint32(12);
      if (kind == 0x56503858) {
        int uint24(int at) =>
            bytes[at] | bytes[at + 1] << 8 | bytes[at + 2] << 16;
        return ratio(uint24(24) + 1, uint24(27) + 1);
      }
      if (kind == 0x5650384c && bytes[20] == 0x2f) {
        final bits = data.getUint32(21, Endian.little);
        return ratio((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1);
      }
      if (kind == 0x56503820 &&
          bytes[23] == 0x9d &&
          bytes[24] == 0x01 &&
          bytes[25] == 0x2a) {
        return ratio(
          data.getUint16(26, Endian.little) & 0x3fff,
          data.getUint16(28, Endian.little) & 0x3fff,
        );
      }
    }
    if (bytes.length < 4 || data.getUint16(0) != 0xffd8) return null;
    var offset = 2;
    var rotated = false;
    while (offset + 4 <= bytes.length && bytes[offset] == 0xff) {
      final marker = bytes[offset + 1];
      if (marker == 0xda || marker == 0xd9) break;
      if (marker == 0xff) {
        offset++;
        continue;
      }
      final length = data.getUint16(offset + 2);
      if (length < 2 || offset + 2 + length > bytes.length) break;
      if (marker == 0xe1 &&
          length >= 16 &&
          data.getUint32(offset + 4) == 0x45786966) {
        final tiff = offset + 10;
        final end = offset + 2 + length;
        final endian = data.getUint16(tiff) == 0x4949
            ? Endian.little
            : Endian.big;
        final directory = tiff + data.getUint32(tiff + 4, endian);
        if (directory >= tiff && directory + 2 <= end) {
          final count = data.getUint16(directory, endian);
          for (
            var entry = directory + 2;
            entry + 12 <= end && entry < directory + 2 + count * 12;
            entry += 12
          ) {
            if (data.getUint16(entry, endian) == 0x0112 &&
                data.getUint16(entry + 2, endian) == 3 &&
                data.getUint32(entry + 4, endian) == 1) {
              final orientation = data.getUint16(entry + 8, endian);
              rotated = orientation >= 5 && orientation <= 8;
              break;
            }
          }
        }
      }
      if (marker >= 0xc0 &&
          marker <= 0xcf &&
          marker != 0xc4 &&
          marker != 0xc8 &&
          marker != 0xcc &&
          length >= 7) {
        final height = data.getUint16(offset + 5);
        final width = data.getUint16(offset + 7);
        return rotated ? ratio(height, width) : ratio(width, height);
      }
      offset += length + 2;
    }
    return null;
  }

  void stopListening() {
    final listener = this.listener;
    if (listener != null) stream?.removeListener(listener);
    this.listener = null;
    stream = null;
  }
}

/// Native Flutter EPUB reader view — no WebView.
///
/// Renders chapters as Flutter widgets using [XhtmlParser].
/// Supports vertical scroll and horizontal pagination modes.
class EpubNativeView extends StatefulWidget {
  final ParsedEpub epub;
  final EpubLocation? initialLocation;
  final ReaderSettings settings;
  final ThemeData theme;
  final void Function(EpubLocation location, double percentage)?
  onLocationChanged;

  /// Exact position while the weighted book percentage is still being indexed.
  /// Consumers can persist this locator with their last known percentage.
  final ValueChanged<EpubLocation>? onPositionBeforeProgress;

  /// Exact one-based first visible page and total for the current book layout.
  /// Null while counting/reflowing; published after layout, never during a curl.
  final ValueChanged<({int current, int total})?>? onPaginatedPageChanged;
  final void Function(String text, String location)? onTextSelected;

  /// The active selection edge's line-height rect in global logical pixels.
  /// Reports null when that edge is absent or clipped out of the viewport.
  /// Geometry updates independently of [onTextSelected], after layout/paint.
  final ValueChanged<Rect?>? onSelectionAnchorChanged;

  /// A confirmed tap on an editable saved highlight, with its visible line rect
  /// in global logical pixels. Synthetic marks are never editable.
  final void Function(String highlightId, Rect anchor)? onHighlightTapped;
  final VoidCallback? onCenterTapped;
  final List<Map<String, dynamic>> highlights;

  /// Optional top page margin in horizontal reading. Vertical flow is unchanged.
  final double? paginatedTopPadding;

  const EpubNativeView({
    super.key,
    required this.epub,
    this.initialLocation,
    required this.settings,
    required this.theme,
    this.onLocationChanged,
    this.onPositionBeforeProgress,
    this.onPaginatedPageChanged,
    this.onTextSelected,
    this.onSelectionAnchorChanged,
    this.onHighlightTapped,
    this.onCenterTapped,
    this.highlights = const [],
    this.paginatedTopPadding,
  });

  @override
  State<EpubNativeView> createState() => EpubNativeViewState();
}

class EpubNativeViewState extends State<EpubNativeView>
    with SingleTickerProviderStateMixin {
  static const double _leftTapZoneFraction = 0.15;
  static const double _rightTapZoneStart = 0.85;
  static const double _trackpadPageThreshold = 280;
  static const Duration _trackpadIdleReset = Duration(milliseconds: 300);
  static const Duration _trackpadLockDuration = Duration(milliseconds: 400);
  static const Duration _doubleTapWindow = Duration(milliseconds: 280);
  static const double _doubleTapDistance = 24;

  // Parsed content per chapter (lazy, cached)
  final Map<int, List<ContentElement>> _parsedChapters = {};
  final Map<TableBlock, _TableLayout> _tableLayouts = {};
  final Map<TextBlock, List<int>> _hyphenationOffsets = Map.identity();
  final Map<TextBlock, ReaderTextPresentation> _textPresentations =
      Map.identity();
  final Map<TextBlock, double> _presentationWidths = Map.identity();
  final Map<TextBlock, TextSpan> _paintedText = Map.identity();
  late TextStyle _baseTextStyle;
  late Color _textColor;
  late Color _linkColor;
  late Color _selectionColor;
  final Map<Uint8List, _RasterImageData> _rasterImages = Map.identity();
  bool _imageLayoutScheduled = false;
  bool _imageLayoutDeferred = false;

  final GlobalKey _viewportKey = GlobalKey();
  final Map<int, List<HighlightRange>> _highlightsByChapter = {};
  final _editableHighlightsByChapter =
      <int, List<({String id, HighlightRange range})>>{};
  List<int>? _bookOffsets;
  final Map<int, int> _chapterWeights = {};
  List<int>? _indexOffsets;
  int? _progressFrameCallback;
  final Map<int, Map<String, int>> _chapterAnchors = {};
  final Map<int, List<ContentLink>> _chapterLinks = {};
  final Set<_SelectionScopeData> _selectionScopes = {};

  // Horizontal mode pagination state
  List<_PageInfo> _paginatedPages = [];
  int _currentPageIndex = 0;
  bool _isDualPage = false;
  (Size, EdgeInsets)? _lastPaginationGeometry;
  _PaginationWork? _paginationWork;
  int? _paginationFrameCallback;
  static const _pageCountQuietPeriod = Duration(milliseconds: 300);
  static const _pageCountSliceInterval = Duration(milliseconds: 16);
  Timer? _pageCountTimer;
  bool _pageCountVisible = false;
  bool _countingPages = false;
  _VisiblePagination? _retainedPagination;
  ({int current, int total})? _lastPageReport;
  bool _hasPageReport = false;
  bool _pageReportScheduled = false;
  bool? _queuedPageTurn;
  final GlobalKey _pageBoundaryKey = GlobalKey();
  final GlobalKey _destinationBoundaryKey = GlobalKey();
  late final AnimationController _pageTurnController;
  ui.Image? _pageTurnImage;
  ui.Image? _pageTurnDestinationImage;
  int? _pageTurnTargetIndex;
  bool _pageTurnForward = true;
  bool _pageTurnDragging = false;
  bool _acceptPageDrag = false;
  double _pageTurnVerticalBias = 0.65;
  Size? _lastViewportSize;
  EpubLocation? _logicalLocation;
  EpubLocation? _pendingRestore;
  bool _restoreScheduled = false;
  bool _scrollReportScheduled = false;
  bool _verticalUserScroll = false;
  _VerticalLayout? _verticalLayout;
  ContentLink? _pointerDownLink;
  int? _pointerDownLinkChapter;

  // Available page height for constraining images in horizontal mode
  double _currentPageHeight = 0;

  // Tap/swipe detection via raw pointer events (bypasses gesture arena)
  Offset? _pointerDownPos;
  DateTime? _pointerDownTime;
  Offset? _lastTapPos;
  DateTime? _lastTapTime;
  PointerDeviceKind? _pointerDownKind;
  double _touchHorizontalDragDx = 0;
  Timer? _highlightTapTimer;
  String? _pointerDownHighlightId;
  Duration? _highlightPointerDownTime;
  bool _highlightPointerMoved = false;

  // Trackpad two-finger scroll accumulator for page turns
  double _scrollAccumulator = 0;
  DateTime? _lastScrollTime;
  DateTime? _lastTrackpadPageTurnTime;

  int _layoutGeneration = 0;
  bool _hasActiveSelection = false;
  _SelectionScopeData? _activeSelectionScope;
  bool _activeSelectionForEnd = true;
  bool _selectionAnchorScheduled = false;
  Rect? _lastSelectionAnchor;

  @override
  void initState() {
    super.initState();
    _updateTextStyle();
    _textColor = widget.settings.resolvedTextColor;
    _linkColor = widget.settings.resolvedLinkColor;
    _selectionColor = widget.settings.resolvedSelectionColor;
    _pageTurnController = AnimationController(vsync: this);
    _pendingRestore =
        widget.initialLocation ??
        EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true);
    _readHighlights();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageCountVisible = TickerMode.valuesOf(context).enabled;
    if (_pageCountVisible) {
      _schedulePageCount();
    } else {
      _cancelPageCount();
    }
  }

  @override
  void didUpdateWidget(covariant EpubNativeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onHighlightTapped != widget.onHighlightTapped) {
      _cancelHighlightTap();
    }
    if (oldWidget.onSelectionAnchorChanged == null &&
        widget.onSelectionAnchorChanged != null) {
      _lastSelectionAnchor = null;
      _scheduleSelectionAnchor();
    }
    if ((oldWidget.onPaginatedPageChanged == null) !=
        (widget.onPaginatedPageChanged == null)) {
      _cancelPageCount();
      _hasPageReport = false;
      _schedulePaginatedPageReport();
      _schedulePagination();
      _reportProgressAfterLayout();
    }
    final highlightsChanged = !listEquals(
      oldWidget.highlights,
      widget.highlights,
    );
    if (highlightsChanged) _readHighlights();
    final needsReparse =
        oldWidget.epub != widget.epub ||
        oldWidget.settings.fontFamily != widget.settings.fontFamily ||
        oldWidget.settings.fontSize != widget.settings.fontSize ||
        oldWidget.settings.fontWeight != widget.settings.fontWeight ||
        oldWidget.settings.lineHeight != widget.settings.lineHeight;
    final needsRepagination =
        needsReparse ||
        oldWidget.settings.paragraphIndent != widget.settings.paragraphIndent ||
        oldWidget.settings.paragraphSpacing !=
            widget.settings.paragraphSpacing ||
        oldWidget.settings.hyphenation != widget.settings.hyphenation ||
        oldWidget.settings.textAlign != widget.settings.textAlign ||
        oldWidget.settings.horizontalPadding !=
            widget.settings.horizontalPadding ||
        oldWidget.paginatedTopPadding != widget.paginatedTopPadding ||
        oldWidget.settings.pageHeightFraction !=
            widget.settings.pageHeightFraction ||
        oldWidget.settings.readingMode != widget.settings.readingMode ||
        oldWidget.settings.enableDualPageSpread !=
            widget.settings.enableDualPageSpread;
    final textColor = widget.settings.resolvedTextColor;
    if (highlightsChanged || needsRepagination) _cancelHighlightTap();
    final linkColor = widget.settings.resolvedLinkColor;
    final selectionColor = widget.settings.resolvedSelectionColor;
    final paletteChanged =
        _textColor != textColor ||
        _linkColor != linkColor ||
        _selectionColor != selectionColor ||
        oldWidget.settings.backgroundColor != widget.settings.backgroundColor;
    _textColor = textColor;
    _linkColor = linkColor;
    _selectionColor = selectionColor;
    if (paletteChanged) _clearPageTurn();

    if (oldWidget.epub != widget.epub) {
      _retainedPagination = null;
      _hasPageReport = false;
      for (final image in _rasterImages.values) {
        image.stopListening();
      }
      _rasterImages.clear();
      _cancelProgressIndex();
      _bookOffsets = null;
      _chapterWeights.clear();
      _logicalLocation = null;
      _pendingRestore =
          widget.initialLocation ??
          EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true);
      _chapterAnchors.clear();
      _chapterLinks.clear();
    } else if (needsRepagination) {
      _retainVisiblePagination();
      _pendingRestore ??= _captureLocation(oldWidget.settings.readingMode);
    }
    if (needsReparse) _updateTextStyle();
    if (needsRepagination) _textPresentations.clear();
    if (needsRepagination) _presentationWidths.clear();
    if (needsRepagination || paletteChanged || highlightsChanged)
      _paintedText.clear();
    if (needsReparse) {
      _parsedChapters.clear();
      _hyphenationOffsets.clear();
      _chapterAnchors.clear();
      _chapterLinks.clear();
    }
    if (needsRepagination) {
      if (widget.settings.readingMode == ReadingMode.vertical) {
        _retainedPagination = null;
        _hasPageReport = false;
      }
      _clearPageTurn();
      _hasActiveSelection = false;
      _activeSelectionScope = null;
      _scheduleSelectionAnchor();
      _tableLayouts.clear();
      _verticalLayout = null;
      _invalidatePagination();
      _layoutGeneration++;
    }
  }

  @override
  void dispose() {
    _cancelHighlightTap();
    _cancelProgressIndex();
    _cancelPaginationCallback();
    _cancelPageCount();
    _pageTurnController.dispose();
    _pageTurnImage?.dispose();
    _pageTurnDestinationImage?.dispose();
    for (final image in _rasterImages.values) {
      image.stopListening();
    }
    super.dispose();
  }

  void _readHighlights() {
    _highlightsByChapter.clear();
    _editableHighlightsByChapter.clear();
    for (final highlight in widget.highlights) {
      final chapter = highlight['chapterIndex'] as int;
      final range = HighlightRange(
        startOffset: highlight['startOffset'] as int,
        endOffset: highlight['endOffset'] as int,
        color: highlight['color'] as String,
      );
      (_highlightsByChapter[chapter] ??= []).add(range);
      final id = highlight['highlightId'];
      if (highlight['editable'] == true && id is String && id.isNotEmpty) {
        final color = range.color.replaceFirst('#', '');
        if (color.length == 6 && int.tryParse(color, radix: 16) != null) {
          (_editableHighlightsByChapter[chapter] ??= []).add((
            id: id,
            range: range,
          ));
        }
      }
    }
  }

  RenderParagraph? _paragraphForKey(GlobalKey? key) {
    final root = key?.currentContext?.findRenderObject();
    RenderParagraph? paragraph;
    void visit(RenderObject render) {
      if (paragraph != null) return;
      if (render is RenderParagraph) {
        paragraph = render;
      } else {
        render.visitChildren(visit);
      }
    }

    if (root != null) visit(root);
    return paragraph;
  }

  (String, Rect)? _highlightAt(Offset position) {
    if (widget.onHighlightTapped == null ||
        _editableHighlightsByChapter.isEmpty ||
        _pageTurnImage != null) {
      return null;
    }
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached || !viewport.hasSize) {
      return null;
    }
    var visible = MatrixUtils.transformRect(
      viewport.getTransformTo(null),
      Offset.zero & viewport.size,
    );
    final screenSize = MediaQuery.maybeOf(context)?.size;
    if (screenSize != null) {
      visible = visible.intersect(Offset.zero & screenSize);
    }
    if (!visible.contains(position)) return null;

    for (final scope in _selectionScopes) {
      final highlights = _editableHighlightsByChapter[scope.chapterIndex];
      if (highlights == null) continue;
      var scopeVisible = visible;
      final pageViewport = scope.pageScrollKey?.currentContext
          ?.findRenderObject();
      if (pageViewport is RenderBox &&
          pageViewport.attached &&
          pageViewport.hasSize) {
        scopeVisible = scopeVisible.intersect(
          MatrixUtils.transformRect(
            pageViewport.getTransformTo(null),
            Offset.zero & pageViewport.size,
          ),
        );
      }
      if (!scopeVisible.contains(position)) continue;
      for (final entry in scope.textKeys.entries) {
        final render = _paragraphForKey(entry.value);
        if (render == null || !render.hasSize || !render.attached) continue;
        final local = render.globalToLocal(position);
        if (!(Offset.zero & render.size).contains(local)) continue;
        final blockEnd = scope.textEnds[entry.key]!;
        // Later highlights paint over earlier ones.
        for (var index = highlights.length - 1; index >= 0; index--) {
          final highlight = highlights[index];
          final start = math.max(highlight.range.startOffset, entry.key);
          final end = math.min(highlight.range.endOffset, blockEnd);
          if (start >= end) continue;
          final boxes = render.getBoxesForSelection(
            TextSelection(
              baseOffset: readerDisplayOffset(render.text, start - entry.key),
              extentOffset: readerDisplayOffset(render.text, end - entry.key),
            ),
          );
          for (final box in boxes) {
            final rect = box.toRect();
            if (!rect.contains(local)) continue;
            final anchor = MatrixUtils.transformRect(
              render.getTransformTo(null),
              rect,
            ).intersect(scopeVisible);
            if (anchor.isFinite &&
                !anchor.isEmpty &&
                anchor.contains(position)) {
              return (highlight.id, anchor);
            }
          }
        }
      }
    }
    return null;
  }

  void _cancelHighlightTap() {
    _highlightTapTimer?.cancel();
    _highlightTapTimer = null;
    _pointerDownHighlightId = null;
    _highlightPointerDownTime = null;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_pointerDownHighlightId != null &&
        _pointerDownPos != null &&
        (event.localPosition - _pointerDownPos!).distance > kTouchSlop) {
      _highlightPointerMoved = true;
    }
  }

  bool _handleHighlightPointerUp(PointerUpEvent event) {
    final id = _pointerDownHighlightId;
    final downTime = _highlightPointerDownTime;
    if (id == null || downTime == null) return false;
    _pointerDownHighlightId = null;
    _highlightPointerDownTime = null;
    final isTap =
        !_highlightPointerMoved &&
        (event.localPosition - _pointerDownPos!).distance < kTouchSlop &&
        event.timeStamp - downTime < const Duration(milliseconds: 300);
    if (isTap &&
        !_isRepeatedTap(event.localPosition) &&
        !_hasActiveSelection &&
        _highlightAt(event.position)?.$1 == id) {
      // Wait until a second tap can no longer turn this into word selection.
      _highlightTapTimer = Timer(_doubleTapWindow, () {
        _highlightTapTimer = null;
        if (!mounted || _hasActiveSelection) return;
        final hit = _highlightAt(event.position);
        if (hit != null && hit.$1 == id) {
          widget.onHighlightTapped?.call(hit.$1, hit.$2);
        }
      });
    }
    _lastTapPos = event.localPosition;
    _lastTapTime = DateTime.now();
    _pointerDownPos = null;
    _pointerDownTime = null;
    _pointerDownKind = null;
    return true;
  }

  // ---------------------------------------------------------------------------
  // Raw pointer detection (taps + swipes — bypasses gesture arena)
  // ---------------------------------------------------------------------------

  void _onPointerDown(PointerDownEvent e) {
    _cancelHighlightTap();
    if (_pageTurnImage != null) return;
    _pointerDownPos = e.localPosition;
    _pointerDownTime = DateTime.now();
    _pointerDownKind = e.kind;
    _pointerDownLink = null;
    _pointerDownLinkChapter = null;
    for (final scope in _selectionScopes) {
      for (final entry in scope.textKeys.entries) {
        final render = _paragraphForKey(entry.value);
        if (render == null || !render.hasSize || !render.attached) continue;
        final local = render.globalToLocal(e.position);
        if (!(Offset.zero & render.size).contains(local)) continue;
        final blockStart = entry.key;
        final blockEnd = scope.textEnds[blockStart]!;
        for (final link
            in _chapterLinks[scope.chapterIndex] ?? const <ContentLink>[]) {
          final start = math.max(link.startOffset, blockStart);
          final end = math.min(link.endOffset, blockEnd);
          if (start >= end) continue;
          final boxes = render.getBoxesForSelection(
            TextSelection(
              baseOffset: readerDisplayOffset(render.text, start - blockStart),
              extentOffset: readerDisplayOffset(render.text, end - blockStart),
            ),
          );
          if (boxes.any((box) => box.toRect().contains(local))) {
            _pointerDownLink = link;
            _pointerDownLinkChapter = scope.chapterIndex;
            return;
          }
        }
      }
      for (final leaf in contentLeaves(
        scope.elements,
      ).whereType<ImageBlock>()) {
        final render = scope.imageKeys[leaf.charStart]?.currentContext
            ?.findRenderObject();
        if (render is! RenderBox || !render.hasSize || !render.attached) {
          continue;
        }
        final ratio = _imageAspectRatio(leaf, painted: true);
        final fitted = ratio == null
            ? render.size
            : applyBoxFit(
                BoxFit.contain,
                Size(ratio, 1),
                render.size,
              ).destination;
        final painted = Alignment.center.inscribe(
          fitted,
          Offset.zero & render.size,
        );
        if (!painted.contains(render.globalToLocal(e.position))) continue;
        for (final link
            in _chapterLinks[scope.chapterIndex] ?? const <ContentLink>[]) {
          if (link.startOffset < leaf.charEnd &&
              link.endOffset > leaf.charStart) {
            _pointerDownLink = link;
            _pointerDownLinkChapter = scope.chapterIndex;
            return;
          }
        }
      }
    }
    if (!_hasActiveSelection && e.buttons == kPrimaryButton) {
      _pointerDownHighlightId = _highlightAt(e.position)?.$1;
      _highlightPointerDownTime = e.timeStamp;
      _highlightPointerMoved = false;
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    if (_pointerDownPos == null || _pointerDownTime == null) return;
    final link = _pointerDownLink;
    if (link != null) {
      final chapterIndex = _pointerDownLinkChapter!;
      final isTap =
          (e.localPosition - _pointerDownPos!).distance < 20 &&
          DateTime.now().difference(_pointerDownTime!).inMilliseconds < 300;
      _pointerDownPos = null;
      _pointerDownTime = null;
      _pointerDownKind = null;
      _pointerDownLink = null;
      _pointerDownLinkChapter = null;
      if (isTap && !_hasActiveSelection) _openLink(link.href, chapterIndex);
      return;
    }
    if (_handleHighlightPointerUp(e)) return;

    if (widget.settings.readingMode == ReadingMode.horizontal &&
        _isTouchPointer(_pointerDownKind)) {
      final delta = e.localPosition - _pointerDownPos!;
      final dist = delta.distance;
      final dur = DateTime.now().difference(_pointerDownTime!);

      if (dist < 20 && dur.inMilliseconds < 300) {
        final isRepeatedTap = _isRepeatedTap(e.localPosition);
        _lastTapPos = e.localPosition;
        _lastTapTime = DateTime.now();

        if (!isRepeatedTap && !_hasActiveSelection) {
          _handleTap(e.localPosition);
        }
      }

      _pointerDownPos = null;
      _pointerDownTime = null;
      _pointerDownKind = null;
      return;
    }

    final delta = e.localPosition - _pointerDownPos!;
    final dist = delta.distance;
    final dur = DateTime.now().difference(_pointerDownTime!);

    if (dist < 20 && dur.inMilliseconds < 300) {
      final isRepeatedTap = _isRepeatedTap(e.localPosition);
      _lastTapPos = e.localPosition;
      _lastTapTime = DateTime.now();

      if (!isRepeatedTap && !_hasActiveSelection) {
        _handleTap(e.localPosition);
      }
    }

    _pointerDownPos = null;
    _pointerDownTime = null;
    _pointerDownKind = null;
  }

  bool _isRepeatedTap(Offset currentTapPos) {
    if (_lastTapPos == null || _lastTapTime == null) {
      return false;
    }

    final tapDistance = (currentTapPos - _lastTapPos!).distance;
    final tapAge = DateTime.now().difference(_lastTapTime!);
    return tapDistance <= _doubleTapDistance && tapAge <= _doubleTapWindow;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    _cancelHighlightTap();
    if (widget.settings.readingMode != ReadingMode.horizontal) return;
    if (event is PointerScrollEvent) {
      if (event.scrollDelta.dy.abs() >= event.scrollDelta.dx.abs() &&
          _scrollablePageAt(event.position)) {
        return;
      }
      final delta = event.scrollDelta.dx.abs() > event.scrollDelta.dy.abs()
          ? event.scrollDelta.dx
          : event.scrollDelta.dy;
      _consumeTrackpadDelta(delta);
    }
  }

  void _onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    _cancelHighlightTap();
    if (widget.settings.readingMode != ReadingMode.horizontal) return;
    if (event.panDelta.dy.abs() >= event.panDelta.dx.abs() &&
        _scrollablePageAt(event.position)) {
      return;
    }
    final delta = event.panDelta.dx.abs() > event.panDelta.dy.abs()
        ? event.panDelta.dx
        : event.panDelta.dy;
    _consumeTrackpadDelta(delta);
  }

  bool _scrollablePageAt(Offset position) {
    for (final scope in _selectionScopes) {
      final controller = scope.pageScrollController;
      final render = scope.pageScrollKey?.currentContext?.findRenderObject();
      if (controller == null ||
          !controller.hasClients ||
          controller.position.maxScrollExtent <= 0 ||
          render is! RenderBox) {
        continue;
      }
      if ((Offset.zero & render.size).contains(
        render.globalToLocal(position),
      )) {
        return true;
      }
    }
    return false;
  }

  void _consumeTrackpadDelta(double delta) {
    final now = DateTime.now();
    if (_lastScrollTime != null &&
        now.difference(_lastScrollTime!) > _trackpadIdleReset) {
      _scrollAccumulator = 0;
    }
    _lastScrollTime = now;

    if (_lastTrackpadPageTurnTime != null &&
        now.difference(_lastTrackpadPageTurnTime!) < _trackpadLockDuration) {
      return;
    }

    _scrollAccumulator += delta;
    if (_scrollAccumulator.abs() < _trackpadPageThreshold) {
      return;
    }

    final direction = _scrollAccumulator > 0 ? 1 : -1;
    _scrollAccumulator = 0;
    _lastTrackpadPageTurnTime = now;
    if (direction > 0) {
      _prevPage();
    } else {
      _nextPage();
    }
  }

  void _handleTap(Offset localPos) {
    if (widget.settings.readingMode == ReadingMode.vertical) {
      widget.onCenterTapped?.call();
      return;
    }

    // Horizontal mode: left 15% → prev, center 70% → toggle UI, right 15% → next
    final width = context.size?.width ?? 1;
    final x = localPos.dx;

    if (x < width * _leftTapZoneFraction) {
      _prevPage();
    } else if (x > width * _rightTapZoneStart) {
      _nextPage();
    } else {
      _cancelPageCount();
      widget.onCenterTapped?.call();
      _schedulePageCount();
    }
  }

  void _onTouchHorizontalDragStart(DragStartDetails details) {
    _cancelHighlightTap();
    _touchHorizontalDragDx = 0;
    _acceptPageDrag =
        _pageTurnImage == null &&
        !_hasActiveSelection &&
        _pendingRestore == null;
    _pageTurnDragging = _acceptPageDrag;
  }

  void _onTouchHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_acceptPageDrag) return;
    _touchHorizontalDragDx += details.delta.dx;
    if (MediaQuery.disableAnimationsOf(context)) return;
    final forward = _touchHorizontalDragDx < 0;
    if (_pageTurnImage == null && !_beginPageTurn(forward)) return;
    if (forward != _pageTurnForward) {
      final target = _adjacentPageIndex(forward);
      if (target != _currentPageIndex) {
        final oldDestination = _pageTurnDestinationImage;
        setState(() {
          _pageTurnForward = forward;
          _pageTurnTargetIndex = target;
          _pageTurnDestinationImage = null;
        });
        if (oldDestination != null) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => oldDestination.dispose(),
          );
        }
        if (_isDualPage) _captureTurnDestination();
      }
    }
    final directedDx = _pageTurnForward
        ? -_touchHorizontalDragDx
        : _touchHorizontalDragDx;
    final width = _lastViewportSize?.width ?? 1;
    _pageTurnController.value = (directedDx / width).clamp(0.0, 1.0);
  }

  void _onTouchHorizontalDragEnd(DragEndDetails details) {
    if (!_acceptPageDrag) return;
    _acceptPageDrag = false;
    _pageTurnDragging = false;
    final velocity = details.velocity.pixelsPerSecond.dx;
    final totalDx = _touchHorizontalDragDx;
    _touchHorizontalDragDx = 0;
    if (_pageTurnImage == null) {
      final width = _lastViewportSize?.width ?? 1;
      if (totalDx.abs() >= width * 0.28 || velocity.abs() >= 600) {
        _requestPageTurn(velocity.abs() >= 600 ? velocity < 0 : totalDx < 0);
      }
      return;
    }
    final directedVelocity = _pageTurnForward ? -velocity : velocity;
    final complete = directedVelocity.abs() >= 600
        ? directedVelocity > 0
        : _pageTurnController.value >= 0.28;
    _settlePageTurn(complete);
  }

  void _onTouchHorizontalDragCancel() {
    _acceptPageDrag = false;
    _touchHorizontalDragDx = 0;
    if (!_pageTurnDragging) return;
    _pageTurnDragging = false;
    if (_pageTurnImage != null) _settlePageTurn(false);
  }

  bool _isTouchPointer(PointerDeviceKind? kind) {
    return kind == PointerDeviceKind.touch ||
        kind == PointerDeviceKind.stylus ||
        kind == PointerDeviceKind.invertedStylus;
  }

  // ---------------------------------------------------------------------------
  // Scroll & progress
  // ---------------------------------------------------------------------------

  bool _onVerticalScrollNotification(ScrollNotification notification) {
    _scheduleSelectionAnchor();
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _verticalUserScroll = true;
    } else if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _verticalUserScroll = true;
    } else if (notification is ScrollEndNotification) {
      _verticalUserScroll = false;
    }
    // A remounted short book can spring back to its physical scroll bounds.
    // That layout correction must not replace an explicit navigation target.
    if (notification is ScrollUpdateNotification && _verticalUserScroll) {
      _onScroll();
    }
    return false;
  }

  void _onScroll() {
    _cancelHighlightTap();
    if (widget.settings.readingMode != ReadingMode.vertical ||
        _pendingRestore != null ||
        _scrollReportScheduled) {
      return;
    }
    // ScrollPosition dispatches updates as soon as pixels change, before the
    // viewport lays out its new offset. Read glyph positions after that layout,
    // coalescing all drag/ballistic updates in the same frame.
    final generation = _layoutGeneration;
    _scrollReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollReportScheduled = false;
      if (!mounted ||
          generation != _layoutGeneration ||
          widget.settings.readingMode != ReadingMode.vertical ||
          _pendingRestore != null) {
        return;
      }
      _logicalLocation = _captureVerticalLocation() ?? _logicalLocation;
      _reportProgress();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _onHorizontalPageScroll(_SelectionScopeData scope) {
    _cancelHighlightTap();
    _scheduleSelectionAnchor();
    if (widget.settings.readingMode != ReadingMode.horizontal ||
        _pageTurnImage != null ||
        _pendingRestore != null ||
        _scrollReportScheduled) {
      return;
    }
    final generation = _layoutGeneration;
    _scrollReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollReportScheduled = false;
      if (!mounted ||
          generation != _layoutGeneration ||
          !_selectionScopes.contains(scope) ||
          widget.settings.readingMode != ReadingMode.horizontal ||
          _pageTurnImage != null ||
          _pendingRestore != null) {
        return;
      }
      final viewport = scope.pageScrollKey?.currentContext?.findRenderObject();
      if (viewport is! RenderBox || !viewport.hasSize) return;
      final top = viewport.localToGlobal(Offset.zero).dy;
      _logicalLocation =
          _captureVisibleLocation([scope], top, top + viewport.size.height) ??
          _logicalLocation;
      _reportProgress();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  EpubLocation _captureLocation(ReadingMode mode) {
    if (_logicalLocation != null) return _logicalLocation!;
    if (mode == ReadingMode.vertical) {
      return _captureVerticalLocation() ??
          EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true);
    }
    if (_paginatedPages.isEmpty) {
      return widget.initialLocation ??
          EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true);
    }
    final page =
        _paginatedPages[_currentPageIndex.clamp(0, _paginatedPages.length - 1)];
    return EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: page.chapterIndex,
      charOffset: page.charStart,
    );
  }

  EpubLocation? _captureVerticalLocation() {
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final top = viewport.localToGlobal(Offset.zero).dy + _contentInsets().top;
    final bottom =
        viewport.localToGlobal(Offset.zero).dy + viewport.size.height;
    return _captureVisibleLocation(_selectionScopes, top, bottom);
  }

  EpubLocation? _captureVisibleLocation(
    Iterable<_SelectionScopeData> scopes,
    double top,
    double bottom,
  ) {
    _SelectionScopeData? firstScope;
    int? firstStart;
    var firstTop = double.infinity;
    for (final scope in scopes) {
      for (final entry in scope.elementKeys.entries) {
        final render = entry.value.currentContext?.findRenderObject();
        if (render is! RenderBox || !render.hasSize || !render.attached)
          continue;
        final y = render.localToGlobal(Offset.zero).dy;
        if (y + render.size.height <= top || y >= bottom || y >= firstTop) {
          continue;
        }
        firstScope = scope;
        firstStart = entry.key;
        firstTop = y;
      }
    }
    if (firstScope == null || firstStart == null) return null;
    final paragraph = _paragraphForKey(firstScope.textKeys[firstStart]);
    final position = paragraph != null
        ? paragraph
              .getPositionForOffset(
                Offset(
                  0,
                  math.max(0.0, top - paragraph.localToGlobal(Offset.zero).dy),
                ),
              )
              .offset
        : 0;
    return EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: firstScope.chapterIndex,
      charOffset:
          firstStart +
          (paragraph == null
              ? 0
              : readerSourceOffset(paragraph.text, position)),
    );
  }

  void _handleSelectionChanged(SelectedContent? content) {
    _scheduleSelectionAnchor();
    final selectedText = content?.plainText.trim() ?? '';
    _hasActiveSelection = selectedText.isNotEmpty;
    if (selectedText.isEmpty) {
      widget.onTextSelected?.call('', '');
      return;
    }

    final resolvedSelection = _resolveSelectionRange();
    if (resolvedSelection == null) {
      _hasActiveSelection = false;
      widget.onTextSelected?.call('', '');
      return;
    }

    final chapterIndex = resolvedSelection.chapterIndex;
    final startOffset = resolvedSelection.startOffset;
    final endOffset = resolvedSelection.endOffset;
    final chapterWeight = _chapterWeight(chapterIndex);
    final scrollFraction = chapterWeight > 0
        ? (startOffset / chapterWeight).clamp(0.0, 1.0)
        : 0.0;

    final location = EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: chapterIndex,
      charOffset: startOffset,
      scrollFraction: scrollFraction,
      bookScrollOffset: null,
      bookScrollFraction: null,
      startOffset: startOffset,
      endOffset: endOffset,
    );

    widget.onTextSelected?.call(selectedText, location.toJson());
  }

  void _selectionEvent(
    _SelectionScopeData scope,
    SelectionEvent event,
    SelectionResult result,
  ) {
    // Other chapters may receive the same routed event while Flutter searches
    // for its target. Only the chapter/page which owns the edge may anchor it.
    if (event.type != SelectionEventType.clear &&
        (result == SelectionResult.end || result == SelectionResult.pending)) {
      _activeSelectionScope = scope;
      _activeSelectionForEnd = event.type != SelectionEventType.startEdgeUpdate;
    }
    _scheduleSelectionAnchor();
  }

  void _scheduleSelectionAnchor() {
    if (!mounted ||
        widget.onSelectionAnchorChanged == null ||
        _selectionAnchorScheduled) {
      return;
    }
    _selectionAnchorScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _selectionAnchorScheduled = false;
      if (!mounted) return;
      final anchor = _selectionAnchor();
      if (anchor == _lastSelectionAnchor) return;
      _lastSelectionAnchor = anchor;
      widget.onSelectionAnchorChanged?.call(anchor);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Rect? _selectionAnchor() {
    final scope = _activeSelectionScope;
    if (scope == null ||
        !_selectionScopes.contains(scope) ||
        _pageTurnImage != null) {
      return null;
    }
    final content = scope.contentKey.currentContext?.findRenderObject();
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (content is! RenderBox ||
        !content.attached ||
        !content.hasSize ||
        viewport is! RenderBox ||
        !viewport.attached ||
        !viewport.hasSize) {
      return null;
    }
    final geometry = scope.selectionDelegate.value;
    if (!geometry.hasSelection ||
        (geometry.status == SelectionStatus.collapsed &&
            !_hasActiveSelection)) {
      return null;
    }
    final point = _activeSelectionForEnd
        ? geometry.endSelectionPoint
        : geometry.startSelectionPoint;
    if (point == null || point.lineHeight <= 0) return null;
    final anchor = MatrixUtils.transformRect(
      content.getTransformTo(null),
      Rect.fromLTWH(
        point.localPosition.dx,
        point.localPosition.dy - point.lineHeight,
        1,
        point.lineHeight,
      ),
    );
    if (!anchor.isFinite || anchor.isEmpty) return null;
    var visible = MatrixUtils.transformRect(
      viewport.getTransformTo(null),
      Offset.zero & viewport.size,
    );
    final screenSize = MediaQuery.maybeOf(context)?.size;
    if (screenSize != null) {
      visible = visible.intersect(Offset.zero & screenSize);
    }
    final pageViewport = scope.pageScrollKey?.currentContext
        ?.findRenderObject();
    if (pageViewport is RenderBox &&
        pageViewport.attached &&
        pageViewport.hasSize) {
      visible = visible.intersect(
        MatrixUtils.transformRect(
          pageViewport.getTransformTo(null),
          Offset.zero & pageViewport.size,
        ),
      );
    }
    return anchor.overlaps(visible) ? anchor.intersect(visible) : null;
  }

  void _reportProgress() {
    final location = _logicalLocation;
    if (location == null ||
        _pendingRestore != null ||
        (widget.onLocationChanged == null &&
            widget.onPositionBeforeProgress == null)) {
      return;
    }
    final weight = _chapterWeight(location.chapterIndex);
    final fraction = weight > 0
        ? (location.charOffset / weight).clamp(0.0, 1.0)
        : 0.0;
    final reported = location.copyWith(scrollFraction: fraction);
    if (widget.onLocationChanged == null || !_ensureBookOffsets()) {
      widget.onPositionBeforeProgress?.call(reported);
      return;
    }
    widget.onLocationChanged?.call(
      reported,
      _isBookEndVisible()
          ? 100.0
          : _computeBookFraction(location.chapterIndex, fraction) * 100,
    );
  }

  bool _isBookEndVisible() {
    final offsets = _bookOffsets!;
    if (offsets.last == 0) return false;
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return false;
    final insets = _contentInsets();
    final top = viewport.localToGlobal(Offset.zero).dy + insets.top;
    final bottom =
        viewport.localToGlobal(Offset.zero).dy +
        viewport.size.height -
        (widget.settings.readingMode == ReadingMode.horizontal
            ? insets.bottom
            : 0);
    for (final scope in _selectionScopes) {
      if (scope.elements.isEmpty ||
          offsets[scope.chapterIndex] + scope.elements.last.charEnd !=
              offsets.last) {
        continue;
      }
      final content = scope.contentKey.currentContext?.findRenderObject();
      if (content is! RenderBox || !content.hasSize) continue;
      // Paragraph spacing is not unread content. In vertical mode the list
      // can also paint text into its bottom padding before reaching the bound.
      final last = scope.elements.last;
      final trailingSpace = last is TextBlock
          ? _textBlockInsets(last).bottom
          : 0.0;
      final end = content
          .localToGlobal(Offset(0, content.size.height - trailingSpace))
          .dy;
      if (end > top && end <= bottom + 0.5) return true;
    }
    return false;
  }

  void _reportProgressAfterLayout() {
    final generation = _layoutGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          generation == _layoutGeneration &&
          _pendingRestore == null) {
        _reportProgress();
      }
    });
  }

  int _chapterWeight(int chapterIndex) {
    if (chapterIndex < 0 || chapterIndex >= widget.epub.chapters.length) {
      return 0;
    }
    if (_chapterWeights[chapterIndex] case final weight?) return weight;
    _parseChapter(chapterIndex);
    final elements = _parsedChapters[chapterIndex]!;
    return elements.isEmpty ? 0 : elements.last.charEnd;
  }

  int _locationCharOffset(EpubLocation location) {
    // Chapter starts do not need XHTML parsing to choose a pagination demand.
    // The parser will still run when content is actually measured or mounted.
    if (location.anchor == null &&
        location.hasExactCharOffset &&
        location.charOffset == 0) {
      return 0;
    }
    _parseChapter(location.chapterIndex);
    final anchorOffset =
        _chapterAnchors[location.chapterIndex]?[location.anchor];
    if (anchorOffset != null) return anchorOffset;
    final length = _chapterWeight(location.chapterIndex);
    if (location.hasExactCharOffset) {
      return location.charOffset.clamp(0, length);
    }
    if (location.startOffset != null && location.endOffset != null) {
      return location.startOffset!.clamp(0, length);
    }
    if (location.scrollFraction > 0) {
      return (location.scrollFraction.clamp(0.0, 1.0) * length).round();
    }
    final htmlLength =
        widget.epub.chapters[location.chapterIndex].htmlContent.length;
    return htmlLength > 0
        ? ((location.charOffset / htmlLength).clamp(0.0, 1.0) * length).round()
        : 0;
  }

  void _cancelProgressIndex() {
    final callback = _progressFrameCallback;
    if (callback != null) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(callback);
      _progressFrameCallback = null;
    }
    _indexOffsets = null;
  }

  // Use the rendering parser, including author CSS and image availability.
  // Never retain its trees for chapters that have not been mounted. Sharing
  // image references here also avoids copying the archive's raster/SVG bytes
  // to a second isolate just to count content offsets.
  bool _ensureBookOffsets() {
    if (_bookOffsets != null) return true;
    if (_progressFrameCallback != null) return false;
    final offsets = _indexOffsets ??= <int>[0];
    _progressFrameCallback = WidgetsBinding.instance.scheduleFrameCallback((_) {
      _progressFrameCallback = null;
      if (!mounted || !identical(offsets, _indexOffsets)) return;
      final watch = Stopwatch()..start();
      while (offsets.length <= widget.epub.chapters.length) {
        final chapter = offsets.length - 1;
        var weight = _chapterWeights[chapter];
        if (weight == null) {
          // A single spine document is indivisible in XhtmlParser. Bound
          // aggregate work between documents, not progress to one vsync each.
          if (watch.elapsedMicroseconds >= 2000) break;
          final elements = _chapterParser(chapter).parse();
          weight = elements.isEmpty ? 0 : elements.last.charEnd;
          _chapterWeights[chapter] = weight;
        }
        offsets.add(offsets.last + weight);
      }
      if (offsets.length <= widget.epub.chapters.length) {
        _ensureBookOffsets();
        return;
      }
      _indexOffsets = null;
      _bookOffsets = offsets;
      if (_pendingRestore != null) {
        // Legacy whole-book fractions cannot seed a provisional chapter-zero
        // viewport or publish an incorrect location while the index is pending.
        setState(() {});
      } else {
        _reportProgressAfterLayout();
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    });
    return false;
  }

  double _computeBookFraction(int chapterIndex, double chapterFraction) {
    final offsets = _bookOffsets!;
    if (offsets.last == 0 ||
        chapterIndex < 0 ||
        chapterIndex + 1 >= offsets.length)
      return 0;
    final weight = offsets[chapterIndex + 1] - offsets[chapterIndex];
    return ((offsets[chapterIndex] + weight * chapterFraction.clamp(0.0, 1.0)) /
            offsets.last)
        .clamp(0.0, 1.0);
  }

  bool _needsLegacyFractionIndex(EpubLocation location) {
    return !location.hasExactCharOffset &&
        !location.cfi.hasRange &&
        location.chapterIndex == 0 &&
        location.anchor == null &&
        location.charOffset == 0 &&
        location.scrollFraction == 0 &&
        location.bookScrollOffset == null &&
        (location.bookScrollFraction ?? 0) > 0;
  }

  bool get _waitingForRestoreIndex {
    final restore = _pendingRestore;
    return restore != null &&
        _needsLegacyFractionIndex(restore) &&
        !_ensureBookOffsets();
  }

  EpubLocation _resolveLegacyFraction(EpubLocation location) {
    if (!_needsLegacyFractionIndex(location)) return location;
    final offsets = _bookOffsets!;
    final absolute =
        (offsets.last * location.bookScrollFraction!.clamp(0.0, 1.0)).round();
    for (var chapter = 0; chapter + 1 < offsets.length; chapter++) {
      if (absolute < offsets[chapter + 1] || chapter + 2 == offsets.length) {
        return EpubLocation.fromPosition(
          hasExactCharOffset: true,
          chapterIndex: chapter,
          charOffset: absolute - offsets[chapter],
        );
      }
    }
    return location;
  }

  // ---------------------------------------------------------------------------
  // Parsing
  // ---------------------------------------------------------------------------

  void _updateTextStyle() {
    _baseTextStyle = TextStyle(
      inherit: false,
      fontFamily: widget.settings.fontFamily,
      fontSize: widget.settings.fontSize,
      fontWeight: FontWeight
          .values[(widget.settings.fontWeight ~/ 100 - 1).clamp(0, 8)],
      height: widget.settings.lineHeight,
    );
  }

  /// Already parsed content anchors, or null while this chapter is unparsed.
  /// Reading this immutable map never starts parsing or layout.
  Map<String, int>? parsedChapterAnchors(int chapterIndex) =>
      _chapterAnchors[chapterIndex];

  void _parseChapter(int index) {
    if (_parsedChapters.containsKey(index)) return;
    if (index < 0 || index >= widget.epub.chapters.length) return;

    final parser = _chapterParser(index);
    final elements = parser.parse();
    _parsedChapters[index] = elements;
    _chapterWeights[index] = elements.isEmpty ? 0 : elements.last.charEnd;
    _chapterAnchors[index] = Map.unmodifiable(parser.anchors);
    _chapterLinks[index] = List.of(parser.links);
  }

  XhtmlParser _chapterParser(int index) {
    final chapter = widget.epub.chapters[index];
    return XhtmlParser(
      html: chapter.htmlContent,
      images: widget.epub.images,
      documentPath: chapter.fileName,
      stylesheets: widget.epub.stylesheets,
      highlights: const [],
      language: widget.epub.language,
      baseStyle: _baseTextStyle,
    );
  }

  List<int> _hyphenationFor(TextBlock block) {
    if (!widget.settings.hyphenation ||
        block.type == TextBlockType.pre ||
        block.type == TextBlockType.code) {
      return const [];
    }
    return block.hyphenationOffsets ??
        _hyphenationOffsets.putIfAbsent(
          block,
          () => readerHyphenationOffsets(block.span),
        );
  }

  ReaderTextPresentation _presentationFor(TextBlock block, [double? width]) {
    final cached = _textPresentations[block];
    final maxWidth = widget.settings.hyphenation || block.continuesOnNextPage
        ? width ?? double.infinity
        : double.infinity;
    if (cached != null &&
        (width == null || _presentationWidths[block] == maxWidth)) {
      return cached;
    }
    final presentation = ReaderTextPresentation(
      source: block.span,
      hyphenationOffsets: _hyphenationFor(block),
      firstLineIndent:
          block.type == TextBlockType.paragraph && !block.isContinuation
          ? widget.settings.paragraphIndent * widget.settings.fontSize
          : 0,
      trailingHyphen: block.trailingHyphen,
      continuationWidth:
          block.continuesOnNextPage &&
              _alignmentFor(block) == TextAlign.justify &&
              width != null &&
              width.isFinite
          ? width
          : null,
      maxWidth: maxWidth,
      baseStyle: _baseTextStyle,
    );
    _textPresentations[block] = presentation;
    _presentationWidths[block] = maxWidth;
    _paintedText.remove(block);
    return presentation;
  }

  TextAlign _alignmentFor(TextBlock block) =>
      block.type != TextBlockType.paragraph
      ? block.textAlign
      : switch (widget.settings.textAlign) {
          ReaderTextAlign.original => block.textAlign,
          ReaderTextAlign.left => TextAlign.left,
          ReaderTextAlign.justify => TextAlign.justify,
        };

  // ---------------------------------------------------------------------------
  // Navigation
  // ---------------------------------------------------------------------------

  void scrollToChapter(String fileName) {
    final location = _locationFromLocator(fileName);
    if (location == null) return;
    _jumpToLocation(location);
  }

  void goToLocation(EpubLocation location) {
    _jumpToLocation(location);
  }

  void _jumpToLocation(EpubLocation location) {
    _cancelPageCount();
    _clearPageTurn();
    _retainVisiblePagination();
    _queuedPageTurn = null;
    _pendingRestore = location;
    setState(() {
      _layoutGeneration++;
    });
    _scheduleRestore();
  }

  int? _pageIndexForLocation(EpubLocation location) {
    final offset = _locationCharOffset(location);
    final completed = _paginationWork?.completedChapters ?? const <int>{};
    int? last;
    for (var index = 0; index < _paginatedPages.length; index++) {
      final page = _paginatedPages[index];
      if (page.chapterIndex != location.chapterIndex) continue;
      last = index;
      if (offset < page.charEnd || offset <= page.charStart) return index;
    }
    if (!completed.contains(location.chapterIndex)) return null;
    if (last != null) return last;
    for (
      var chapter = location.chapterIndex + 1;
      chapter < widget.epub.chapters.length;
      chapter++
    ) {
      final following = _paginatedPages.indexWhere(
        (page) => page.chapterIndex == chapter,
      );
      if (following >= 0) return following;
      if (!completed.contains(chapter)) return null;
    }
    for (var chapter = location.chapterIndex - 1; chapter >= 0; chapter--) {
      if (!completed.contains(chapter)) return null;
      final preceding = _paginatedPages.lastIndexWhere(
        (page) => page.chapterIndex == chapter,
      );
      if (preceding >= 0) return preceding;
    }
    return null;
  }

  bool _paginationReadyFor(EpubLocation location) {
    final work = _paginationWork;
    if (work == null) return false;
    final index = _pageIndexForLocation(location);
    if (index == null) return work.isComplete;
    if (!_isDualPage) return true;
    // A spread's parity depends on every preceding chapter's page count.
    // Do not show a provisional left/right pairing that later shifts.
    for (
      var chapter = 0;
      chapter < _paginatedPages[index].chapterIndex;
      chapter++
    ) {
      if (!work.completedChapters.contains(chapter)) return false;
    }
    final right = (index ~/ 2) * 2 + 1;
    if (right >= _paginatedPages.length) return work.isComplete;
    return _pagesAreAdjacent(
      _paginatedPages[right - 1],
      _paginatedPages[right],
    );
  }

  EpubLocation _restoreTarget(EpubLocation location) {
    final resolved = _resolveLegacyFraction(location);
    final chapter = resolved.chapterIndex.clamp(
      0,
      widget.epub.chapters.length - 1,
    );
    return EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: chapter,
      anchor: resolved.anchor,
      charOffset: _locationCharOffset(resolved.copyWith(chapterIndex: chapter)),
    );
  }

  double? _legacyPixelOffset(EpubLocation location) {
    if (!location.hasExactCharOffset &&
        !location.cfi.hasRange &&
        location.chapterIndex == 0 &&
        location.anchor == null &&
        location.charOffset == 0 &&
        location.scrollFraction == 0 &&
        (location.bookScrollOffset ?? 0) > 0) {
      return location.bookScrollOffset;
    }
    return null;
  }

  void _scheduleRestore() {
    if (_pendingRestore == null || _restoreScheduled) return;
    if (_waitingForRestoreIndex) return;
    if (widget.epub.chapters.isNotEmpty &&
        widget.settings.readingMode == ReadingMode.horizontal &&
        !_paginationReadyFor(_restoreTarget(_pendingRestore!))) {
      return;
    }
    final generation = _layoutGeneration;
    _restoreScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreScheduled = false;
      if (!mounted || _pendingRestore == null || _waitingForRestoreIndex)
        return;
      if (generation != _layoutGeneration) {
        _scheduleRestore();
        return;
      }
      final location = _pendingRestore!;
      if (widget.epub.chapters.isEmpty) {
        _pendingRestore = null;
        return;
      }
      final target = _restoreTarget(location);
      if (widget.settings.readingMode == ReadingMode.horizontal) {
        if (!_paginationReadyFor(target)) return;
        final page = _pageIndexForLocation(target);
        if (page == null) {
          _pendingRestore = null;
          _logicalLocation = target;
          _reportProgress();
          return;
        }
        final displayed = _paginatedPages[page];
        final resolvedTarget = displayed.chapterIndex == target.chapterIndex
            ? target
            : EpubLocation.fromPosition(
                chapterIndex: displayed.chapterIndex,
                charOffset: displayed.charStart,
                hasExactCharOffset: true,
              );
        _pendingRestore = null;
        _logicalLocation = resolvedTarget;
        _reportProgress();
        _schedulePaginatedPageReport();
        _schedulePagination();
        return;
      }
      // Vertical layout starts at this exact measured chapter/caret in its
      // first frame. There is no visible chapter-zero -> chapter -> pixel
      // scroll sequence, and no intermediate position is published.
      _pendingRestore = null;
      _logicalLocation = _legacyPixelOffset(location) != null
          ? (_captureVerticalLocation() ?? target)
          : target;
      _reportProgress();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  EpubLocation? _locationFromLocator(String locator, {int? fromChapter}) {
    if (widget.epub.chapters.isEmpty) return null;
    final uri = Uri.tryParse(locator);
    if (uri == null || uri.hasScheme || uri.hasAuthority) return null;
    final source = (fromChapter ?? _logicalLocation?.chapterIndex ?? 0).clamp(
      0,
      widget.epub.chapters.length - 1,
    );
    final path = uri.path;
    int? chapterIndex;
    if (path.isEmpty) {
      chapterIndex = source;
    } else {
      final current = widget.epub.chapters[source].fileName;
      final relative = resolveEpubPath(current, locator);
      final packaged = resolveEpubPath('', locator);
      final candidates = {
        if (fromChapter != null && relative != null) relative,
        if (packaged != null) packaged,
        if (fromChapter == null && relative != null) relative,
      };
      for (final candidate in candidates) {
        final index = widget.epub.chapters.indexWhere(
          (chapter) => normalizeEpubArchivePath(chapter.fileName) == candidate,
        );
        if (index >= 0) {
          chapterIndex = index;
          break;
        }
      }
    }
    if (chapterIndex == null || chapterIndex >= widget.epub.chapters.length) {
      return null;
    }
    _parseChapter(chapterIndex);
    final anchor = uri.hasFragment ? Uri.decodeComponent(uri.fragment) : null;
    return EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: chapterIndex,
      anchor: anchor,
      charOffset: _chapterAnchors[chapterIndex]?[anchor] ?? 0,
    );
  }

  Future<void> _openLink(String href, int chapterIndex) async {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    final location = _locationFromLocator(href, fromChapter: chapterIndex);
    if (location != null && mounted) _jumpToLocation(location);
  }

  // ---------------------------------------------------------------------------
  // Horizontal mode: page navigation
  // ---------------------------------------------------------------------------

  int _adjacentPageIndex(bool forward, {int? fromIndex}) {
    final current = fromIndex ?? _currentPageIndex;
    if (_paginatedPages.isEmpty) return current;
    final step = _isDualPage ? 2 : 1;
    final requested = current + (forward ? step : -step);
    if (requested < 0 || requested >= _paginatedPages.length) {
      return current;
    }
    final index = _isDualPage ? (requested ~/ 2) * 2 : requested;
    final end = math.min(
      math.max(index, current) + (_isDualPage ? 1 : 0),
      _paginatedPages.length - 1,
    );
    for (var i = math.min(index, current); i < end; i++) {
      if (!_pagesAreAdjacent(_paginatedPages[i], _paginatedPages[i + 1])) {
        return current;
      }
    }
    final target = _paginatedPages[index];
    if (!_paginationReadyFor(
      EpubLocation.fromPosition(
        chapterIndex: target.chapterIndex,
        charOffset: target.charStart,
        hasExactCharOffset: true,
      ),
    )) {
      return current;
    }
    return index;
  }

  bool _pagesAreAdjacent(_PageInfo left, _PageInfo right) {
    if (left.chapterIndex == right.chapterIndex) {
      return right.pageIndex == left.pageIndex + 1;
    }
    for (
      var chapter = left.chapterIndex;
      chapter < right.chapterIndex;
      chapter++
    ) {
      if (!_paginationWork!.completedChapters.contains(chapter)) return false;
    }
    return right.pageIndex == 0;
  }

  int? _chapterForTurn(bool forward, {int? fromIndex}) {
    final work = _paginationWork;
    if (work == null || work.isComplete || _paginatedPages.isEmpty) return null;
    final visible = math.min(
      (fromIndex ?? _currentPageIndex) + (forward && _isDualPage ? 1 : 0),
      _paginatedPages.length - 1,
    );
    final page = _paginatedPages[visible];
    if (!forward && page.chapterIndex == 0 && page.pageIndex == 0) return null;
    var chapter = page.chapterIndex;
    if (!forward) chapter--;
    while (chapter >= 0 &&
        chapter < widget.epub.chapters.length &&
        work.completedChapters.contains(chapter)) {
      chapter += forward ? 1 : -1;
    }
    return chapter >= 0 && chapter < widget.epub.chapters.length
        ? chapter
        : null;
  }

  void _queuePageTurn(bool forward) {
    final chapter = _chapterForTurn(forward);
    _queuedPageTurn = chapter == null ? null : forward;
    if (chapter == null) return;
    _paginationWork!.prioritize(chapter);
    _schedulePagination();
  }

  void _nextPage() => _requestPageTurn(true);

  void _prevPage() => _requestPageTurn(false);

  void _commitPageIndex(int index) {
    _currentPageIndex = index;
    final page = _paginatedPages[index];
    _logicalLocation = EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: page.chapterIndex,
      charOffset: page.charStart,
    );
    _hasActiveSelection = false;
    _schedulePaginatedPageReport();
    _schedulePagination();
  }

  void _requestPageTurn(bool forward) {
    if (widget.settings.readingMode != ReadingMode.horizontal ||
        _pageTurnImage != null ||
        _pendingRestore != null) {
      return;
    }
    final target = _adjacentPageIndex(forward);
    if (target == _currentPageIndex) {
      _queuePageTurn(forward);
      return;
    }
    _queuedPageTurn = null;
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => _commitPageIndex(target));
      _reportProgressAfterLayout();
    } else if (_beginPageTurn(forward)) {
      _settlePageTurn(true);
    }
  }

  bool _beginPageTurn(bool forward) {
    final target = _adjacentPageIndex(forward);
    if (target == _currentPageIndex || _pendingRestore != null) return false;
    // debugNeedsPaint throws in profile/release; keep it debug-only.
    final boundary = _pageBoundaryKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary ||
        !boundary.hasSize ||
        (kDebugMode && boundary.debugNeedsPaint)) {
      return false;
    }
    // Snapshot once per turn, never per frame. A spread also captures the
    // destination so its left/right page can be printed on the leaf's back.
    final image = boundary.toImageSync(
      pixelRatio: math.min(MediaQuery.devicePixelRatioOf(context), 2.0),
    );
    final height = _lastViewportSize?.height ?? 1;
    setState(() {
      _pageTurnImage = image;
      _pageTurnTargetIndex = target;
      _pageTurnForward = forward;
      _pageTurnVerticalBias = ((_pointerDownPos?.dy ?? height * 0.65) / height)
          .clamp(0.0, 1.0);
    });
    _pageTurnController.value = 0;
    if (_isDualPage) _captureTurnDestination();
    return true;
  }

  void _captureTurnDestination() {
    final image = _pageTurnImage;
    final target = _pageTurnTargetIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(image, _pageTurnImage) ||
          target != _pageTurnTargetIndex ||
          _pageTurnDestinationImage != null) {
        return;
      }
      final boundary = _destinationBoundaryKey.currentContext
          ?.findRenderObject();
      if (boundary is! RenderRepaintBoundary ||
          !boundary.hasSize ||
          (kDebugMode && boundary.debugNeedsPaint)) {
        return;
      }
      setState(() {
        _pageTurnDestinationImage = boundary.toImageSync(
          pixelRatio: math.min(MediaQuery.devicePixelRatioOf(context), 2.0),
        );
      });
    });
  }

  Future<void> _settlePageTurn(bool complete) async {
    final image = _pageTurnImage;
    if (image == null) return;
    final distance = complete
        ? 1 - _pageTurnController.value
        : _pageTurnController.value;
    try {
      await _pageTurnController
          .animateTo(
            complete ? 1 : 0,
            duration: Duration(
              milliseconds: (420 * distance).round().clamp(100, 420),
            ),
            curve: Curves.easeOutCubic,
          )
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted || !identical(image, _pageTurnImage)) return;
    final target = _pageTurnTargetIndex!;
    setState(() {
      _clearPageTurn();
      if (complete) _commitPageIndex(target);
    });
    if (complete) _reportProgressAfterLayout();
  }

  // Also called by reflow/navigation: an interrupted preview never saves a
  // destination that the reader has not actually reached.
  void _clearPageTurn() {
    _pageTurnController.stop(canceled: true);
    final image = _pageTurnImage;
    final destination = _pageTurnDestinationImage;
    _pageTurnImage = null;
    _pageTurnDestinationImage = null;
    _pageTurnTargetIndex = null;
    _pageTurnDragging = false;
    _acceptPageDrag = false;
    if (_imageLayoutDeferred && mounted) {
      _imageLayoutDeferred = false;
      _scheduleImageLayout();
    }
    if (image != null) {
      // The previous painter can remain in the tree until this frame rebuilds.
      WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
    }
    if (destination != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => destination.dispose(),
      );
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.pageDown) {
      _nextPage();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.pageUp) {
      _prevPage();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // Pagination
  // ---------------------------------------------------------------------------

  void _cancelPaginationCallback() {
    final callback = _paginationFrameCallback;
    if (callback != null) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(callback);
      _paginationFrameCallback = null;
    }
  }

  void _retainVisiblePagination() {
    if (_retainedPagination != null ||
        _paginatedPages.isEmpty ||
        _logicalLocation == null ||
        _lastPaginationGeometry == null) {
      return;
    }
    final end = math.min(
      _currentPageIndex + (_isDualPage ? 2 : 1),
      _paginatedPages.length,
    );
    _retainedPagination = _VisiblePagination(
      _paginatedPages.sublist(_currentPageIndex, end),
      _lastPaginationGeometry!,
      _isDualPage,
    );
  }

  void _schedulePaginatedPageReport() {
    if (_pageReportScheduled || widget.onPaginatedPageChanged == null) return;
    _pageReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageReportScheduled = false;
      if (!mounted || widget.onPaginatedPageChanged == null) return;
      ({int current, int total})? report;
      final work = _paginationWork;
      if (widget.settings.readingMode == ReadingMode.horizontal &&
          !_imageLayoutScheduled &&
          !_imageLayoutDeferred &&
          _pendingRestore == null &&
          _pageTurnImage == null &&
          _retainedPagination == null &&
          _paginatedPages.isNotEmpty &&
          work != null &&
          work.pageCounts.length == widget.epub.chapters.length) {
        final page = _paginatedPages[_currentPageIndex];
        var offsets = work.pageOffsets;
        if (offsets == null) {
          offsets = [0];
          for (
            var chapter = 0;
            chapter < widget.epub.chapters.length;
            chapter++
          ) {
            offsets.add(offsets.last + work.pageCounts[chapter]!);
          }
          work.pageOffsets = offsets;
        }
        report = (
          current: offsets[page.chapterIndex] + page.pageIndex + 1,
          total: offsets.last,
        );
      } else if (_pageTurnImage != null) {
        return;
      }
      if (_hasPageReport && _lastPageReport == report) return;
      _hasPageReport = true;
      _lastPageReport = report;
      widget.onPaginatedPageChanged?.call(report);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _invalidatePagination() {
    _cancelPaginationCallback();
    _cancelPageCount();
    if (_paginationWork case final work?) _forgetCountedChapter(work);
    _paginationWork = null;
    _paginatedPages = [];
    _lastPaginationGeometry = null;
    _queuedPageTurn = null;
    _schedulePaginatedPageReport();
  }

  int? _paginationDemand(_PaginationWork work) {
    if (work.isComplete || widget.epub.chapters.isEmpty) return null;
    if (_waitingForRestoreIndex) return null;
    final target = _restoreTarget(
      _pendingRestore ??
          _logicalLocation ??
          widget.initialLocation ??
          EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true),
    );
    final index = _pageIndexForLocation(target);
    if (index != null && _queuedPageTurn != null) {
      final direction = _queuedPageTurn!;
      final current = _isDualPage ? (index ~/ 2) * 2 : index;
      if (_adjacentPageIndex(direction, fromIndex: current) == current) {
        final chapter = _chapterForTurn(direction, fromIndex: current);
        if (chapter != null) return chapter;
      }
    }
    if (index == null) {
      if (!work.completedChapters.contains(target.chapterIndex)) {
        return target.chapterIndex;
      }
      // Empty documents restore to the next readable chapter, or to the last
      // preceding page at the end of the spine. Never skip an unmeasured gap.
      for (
        var chapter = target.chapterIndex + 1;
        chapter < widget.epub.chapters.length;
        chapter++
      ) {
        if (!work.completedChapters.contains(chapter)) return chapter;
      }
      for (var chapter = target.chapterIndex - 1; chapter >= 0; chapter--) {
        if (!work.completedChapters.contains(chapter)) return chapter;
      }
      return null;
    }
    if (_isDualPage) {
      for (
        var chapter = 0;
        chapter < _paginatedPages[index].chapterIndex;
        chapter++
      ) {
        if (!work.completedChapters.contains(chapter)) return chapter;
      }
    }
    // Keep two turns ahead, not an eagerly measured copy of the whole book.
    // Further work resumes on navigation; already measured pages stay cached.
    final pageCount = _isDualPage ? 6 : 3;
    var cursor = _isDualPage ? (index ~/ 2) * 2 : index;
    for (var page = 1; page < pageCount; page++) {
      if (cursor + 1 < _paginatedPages.length &&
          _pagesAreAdjacent(
            _paginatedPages[cursor],
            _paginatedPages[cursor + 1],
          )) {
        cursor++;
        continue;
      }
      for (
        var chapter = _paginatedPages[cursor].chapterIndex;
        chapter < widget.epub.chapters.length;
        chapter++
      ) {
        if (!work.completedChapters.contains(chapter)) return chapter;
      }
      return null;
    }
    return null;
  }

  bool _needsPageCount(_PaginationWork work) =>
      _pageCountVisible &&
      widget.settings.readingMode == ReadingMode.horizontal &&
      widget.onPaginatedPageChanged != null &&
      _pendingRestore == null &&
      _retainedPagination == null &&
      _pageTurnImage == null &&
      !_imageLayoutScheduled &&
      !_imageLayoutDeferred &&
      work.pageCounts.length < widget.epub.chapters.length;

  void _cancelPageCount() {
    _pageCountTimer?.cancel();
    _pageCountTimer = null;
  }

  void _schedulePageCount([Duration delay = _pageCountQuietPeriod]) {
    final work = _paginationWork;
    if (_pageCountTimer != null || work == null || !_needsPageCount(work)) {
      return;
    }
    _pageCountTimer = Timer(delay, () {
      _pageCountTimer = null;
      if (!mounted || !identical(work, _paginationWork)) return;
      if (!_needsPageCount(work)) return;
      final scheduler = SchedulerBinding.instance;
      // TextPainter is root-isolate only. Never spend an animation frame
      // measuring pages solely for the folio, or compete with pending layout.
      if (scheduler.hasScheduledFrame || scheduler.transientCallbackCount > 0) {
        _schedulePageCount();
        return;
      }
      _countingPages = true;
      try {
        _runPageCountSlice(work);
      } finally {
        _countingPages = false;
      }
      if (work.pageCounts.length == widget.epub.chapters.length) {
        _schedulePaginatedPageReport();
      } else {
        _schedulePageCount(_pageCountSliceInterval);
      }
    });
  }

  void _schedulePagination() {
    final work = _paginationWork;
    if (_paginationFrameCallback != null ||
        work == null ||
        !mounted ||
        _pageTurnImage != null ||
        widget.settings.readingMode != ReadingMode.horizontal) {
      return;
    }
    if (_paginationDemand(work) == null) {
      _schedulePageCount();
      return;
    }
    _cancelPageCount();
    _paginationFrameCallback = WidgetsBinding.instance.scheduleFrameCallback((
      _,
    ) {
      _paginationFrameCallback = null;
      if (!mounted || !identical(work, _paginationWork)) return;
      // Navigation and its two-turn lookahead always outrank the book count.
      if (_pageTurnImage == null) {
        if (_paginationDemand(work) != null) {
          setState(() => _runPaginationSlice(work));
        }
        _schedulePaginatedPageReport();
        if (_queuedPageTurn case final direction?) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                identical(work, _paginationWork) &&
                _queuedPageTurn == direction) {
              _requestPageTurn(direction);
            }
          });
        }
      }
      _schedulePagination();
    });
  }

  void _forgetCountedElements(Iterable<ContentElement> elements) {
    for (final element in elements) {
      if (element is TextBlock) {
        _forgetTextPresentation(element);
        _hyphenationOffsets.remove(element);
      } else if (element is TableBlock) {
        _tableLayouts.remove(element);
        for (final cell in element.cells) {
          _forgetCountedElements(cell.elements);
        }
      }
    }
  }

  void _forgetCountedChapter(_PaginationWork work) {
    final elements = work.countElements;
    if (elements == null) return;
    _forgetCountedElements(elements);
    work.countElements = null;
  }

  void _runPageCountSlice(_PaginationWork work) {
    final watch = Stopwatch()..start();
    final size = work.geometry.$1;
    final insets = work.geometry.$2;
    do {
      if (work.countIterator == null) {
        while (work.pageCounts.containsKey(work.nextCountChapter)) {
          work.nextCountChapter++;
        }
        final chapter = work.nextCountChapter;
        work.countChapter = chapter;
        // Continue a measured prefix instead of measuring it a second time.
        work.countIterator = work.iterators.remove(chapter);
        work.countedPages = work.countIterator == null
            ? 0
            : work.renderedCounts[chapter] ?? 0;
        if (work.countIterator == null) {
          var elements = _parsedChapters[chapter];
          if (elements == null) {
            // Only the active counting chapter owns an unmounted source tree.
            elements = _chapterParser(chapter).parse();
            work.countElements = elements;
            _chapterWeights[chapter] = elements.isEmpty
                ? 0
                : elements.last.charEnd;
          }
          work.countIterator = _paginateChapter(
            chapter,
            size.width - insets.horizontal,
            size.height - insets.vertical,
            source: elements,
          ).iterator;
          // A whole XHTML document may already exhaust this slice. Keep its
          // iterator for the next turn rather than also laying out a page now.
          if (watch.elapsedMicroseconds >= 2000) return;
        }
      }
      final chapter = work.countChapter!;
      final iterator = work.countIterator!;
      if (iterator.moveNext()) {
        work.countedPages = iterator.current.pageIndex + 1;
        _forgetCountedElements(iterator.current.elements);
      } else {
        work.pageCounts[chapter] = work.countedPages;
        _forgetCountedChapter(work);
        work.countIterator = null;
        work.countChapter = null;
      }
    } while (work.pageCounts.length < widget.epub.chapters.length &&
        watch.elapsedMicroseconds < 2000);
  }

  void _runPaginationSlice(_PaginationWork work) {
    final watch = Stopwatch()..start();
    final size = work.geometry.$1;
    final insets = work.geometry.$2;
    final contentWidth = size.width - insets.horizontal;
    final contentHeight = size.height - insets.vertical;
    final anchor = _logicalLocation ?? _pendingRestore;
    // One native paragraph/table measurement cannot be interrupted, but a
    // book's remaining pages must never monopolize an input/frame callback.
    do {
      final chapter = _paginationDemand(work);
      if (chapter == null) break;
      work.prioritize(chapter);
      final iterator = work.iterators.putIfAbsent(
        chapter,
        () => _paginateChapter(chapter, contentWidth, contentHeight).iterator,
      );
      if (!iterator.moveNext()) {
        work.completedChapters.add(chapter);
        work.pageCounts[chapter] = work.renderedCounts[chapter] ?? 0;
        work.iterators.remove(chapter);
        work.chapters.removeAt(0);
        continue;
      }
      final page = iterator.current;
      final rendered = work.renderedCounts[chapter] ?? 0;
      if (page.pageIndex < rendered) {
        // A count-only continuation intentionally retained no rendered pages.
        _forgetCountedElements(page.elements);
        continue;
      }
      work.renderedCounts[chapter] = page.pageIndex + 1;
      if (work.countChapter == chapter &&
          work.countedPages == page.pageIndex + 1) {
        // Navigation caught the counter: reuse its remaining iterator.
        work.iterators[chapter] = work.countIterator!;
        _forgetCountedChapter(work);
        work.countIterator = null;
        work.countChapter = null;
      }
      var low = 0;
      var high = work.pages.length;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        final other = work.pages[middle];
        if (other.chapterIndex < page.chapterIndex ||
            (other.chapterIndex == page.chapterIndex &&
                other.pageIndex < page.pageIndex)) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      work.pages.insert(low, page);
    } while (watch.elapsedMicroseconds < 4000);
    if (anchor != null &&
        widget.epub.chapters.isNotEmpty &&
        !_waitingForRestoreIndex) {
      final index = _pageIndexForLocation(_restoreTarget(anchor));
      if (index != null) {
        _currentPageIndex = _isDualPage ? (index ~/ 2) * 2 : index;
      }
    }
  }

  void _paginate(double pageWidth, double pageHeight, double paddingH) {
    final contentInsets = _contentInsets();
    final insets = EdgeInsets.fromLTRB(
      paddingH,
      contentInsets.top,
      paddingH,
      contentInsets.bottom,
    );
    final contentWidth = pageWidth - insets.horizontal;
    final contentHeight = pageHeight - insets.vertical;
    if (!contentWidth.isFinite ||
        !contentHeight.isFinite ||
        contentWidth <= 0 ||
        contentHeight <= 0) {
      _invalidatePagination();
      return;
    }
    final geometry = (Size(pageWidth, pageHeight), insets);
    if (_lastPaginationGeometry == geometry && _paginationWork != null) {
      _schedulePagination();
      return;
    }

    _pendingRestore ??= _captureLocation(ReadingMode.horizontal);
    _retainVisiblePagination();
    _hasActiveSelection = false;
    _invalidatePagination();
    _tableLayouts.clear();
    _textPresentations.clear();
    _presentationWidths.clear();
    _paintedText.clear();
    final chapter = widget.epub.chapters.isEmpty
        ? 0
        : _resolveLegacyFraction(
            _pendingRestore!,
          ).chapterIndex.clamp(0, widget.epub.chapters.length - 1);
    final work = _PaginationWork(
      geometry,
      widget.epub.chapters.length,
      chapter,
    );
    _paginationWork = work;
    _paginatedPages = work.pages;
    _lastPaginationGeometry = geometry;
    // A cold open paints the loading indicator before its first measurement.
    // An already open reader can keep its current passage visible on reflow.
    if (_logicalLocation != null) _runPaginationSlice(work);
    _schedulePagination();
  }

  Iterable<_PageInfo> _paginateChapter(
    int chapter,
    double contentWidth,
    double contentHeight, {
    List<ContentElement>? source,
  }) sync* {
    if (source == null) _parseChapter(chapter);
    final elements =
        source ?? _parsedChapters[chapter] ?? const <ContentElement>[];
    var currentElements = <ContentElement>[];
    var currentHeight = 0.0;
    var pageIndex = 0;
    _PageInfo flushPage() {
      final page = _PageInfo(
        chapterIndex: chapter,
        pageIndex: pageIndex++,
        elements: currentElements,
        isChapterStart: pageIndex == 1,
      );
      currentElements = <ContentElement>[];
      currentHeight = 0;
      return page;
    }

    for (final rawElement in elements) {
      if (rawElement is TextBlock) {
        for (final fragment in _textFragmentsForPagination(
          rawElement,
          contentWidth,
          contentHeight,
          firstPageHeight: contentHeight - currentHeight,
          hasPageContent: currentElements.isNotEmpty,
        )) {
          if (fragment.startsNewPage && currentElements.isNotEmpty) {
            yield flushPage();
          }
          currentElements.add(fragment.block);
          currentHeight += fragment.height;
        }
        continue;
      }
      final paginatedElements = rawElement is TableBlock
          ? _splitTableForPagination(rawElement, contentWidth, contentHeight)
          : [rawElement];
      for (final element in paginatedElements) {
        final height = _measureElementHeight(
          element,
          contentWidth,
          contentHeight,
        );
        if (currentElements.isNotEmpty &&
            currentHeight + height > contentHeight) {
          yield flushPage();
        }
        currentElements.add(element);
        currentHeight += height;
      }
    }
    if (currentElements.isNotEmpty) yield flushPage();
  }

  double _measureElementHeight(
    ContentElement element,
    double contentWidth,
    double pageHeight,
  ) {
    if (element is TextBlock) {
      return _measureTextBlockHeight(element, contentWidth);
    } else if (element is TableBlock) {
      return _layoutTable(element, contentWidth).height;
    } else if (element is ImageBlock) {
      return _imageHeight(element, contentWidth, pageHeight);
    } else if (element is DividerBlock) {
      return 49.0;
    }
    return 0;
  }

  Iterable<({TextBlock block, double height, bool startsNewPage})>
  _textFragmentsForPagination(
    TextBlock block,
    double contentWidth,
    double pageHeight, {
    required double firstPageHeight,
    required bool hasPageContent,
  }) sync* {
    final sourceText = block.span.toPlainText(includeSemanticsLabels: false);
    if (sourceText.isEmpty || block.span is! TextSpan) {
      final height = _measureTextBlockHeight(block, contentWidth);
      yield (
        block: block,
        height: height,
        startsNewPage: hasPageContent && height > firstPageHeight,
      );
      return;
    }
    final keepTogether = switch (block.type) {
      TextBlockType.h1 ||
      TextBlockType.h2 ||
      TextBlockType.h3 ||
      TextBlockType.h4 ||
      TextBlockType.h5 ||
      TextBlockType.h6 => true,
      _ => false,
    };
    // Shape only enough source for the next page, with a line of lookahead.
    // Measuring a chapter-sized paragraph first defeats time-sliced pagination:
    // its hyphen selection alone can otherwise block the first frame for seconds.
    final graphemes = sourceText.characters.iterator;
    var windowEnd = 0;
    var localStart = 0;
    var availableHeight = firstPageHeight;
    var startsNewPage = false;
    while (localStart < sourceText.length) {
      var requestedEnd = math.min(sourceText.length, localStart + 512);
      late TextBlock window;
      late ReaderTextPresentation presentation;
      late EdgeInsets insets;
      late double height;
      late List<({int end, double bottom})> lines;
      final measurementHeight = keepTogether && localStart == 0
          ? pageHeight
          : availableHeight;
      while (true) {
        while (windowEnd < requestedEnd && graphemes.moveNext()) {
          windowEnd += graphemes.current.length;
        }
        window = _textBlockFragment(
          block,
          localStart,
          windowEnd,
          sourceText.length,
        );
        final painter = _layoutTextBlock(window, contentWidth);
        presentation = _presentationFor(window);
        insets = _textBlockInsets(window);
        height = painter.height + insets.vertical;
        final plainText = presentation.span.toPlainText(
          includeSemanticsLabels: false,
        );
        lines = [];
        for (final line in _textPaginationLines(painter, plainText)) {
          final end = presentation.toSource(line.end);
          if (end <= 0) continue;
          final measured = (end: end, bottom: line.bottom);
          if (lines.isNotEmpty && lines.last.end == end) {
            lines[lines.length - 1] = measured;
          } else {
            lines.add(measured);
          }
        }
        painter.dispose();
        if (windowEnd == sourceText.length || height > measurementHeight) break;
        if (!identical(window, block)) _forgetTextPresentation(window);
        requestedEnd = math.min(
          sourceText.length,
          localStart + (windowEnd - localStart) * 2,
        );
      }
      if (windowEnd == sourceText.length &&
          (height <= availableHeight ||
              (keepTogether && localStart == 0 && height <= pageHeight))) {
        yield (
          block: window,
          height: height,
          startsNewPage:
              startsNewPage || (hasPageContent && height > availableHeight),
        );
        return;
      }
      // Lookahead maps are temporary; only actual page fragments stay cached.
      if (!identical(window, block)) _forgetTextPresentation(window);
      var lastLine = 0;
      while (lastLine + 1 < lines.length) {
        final next = lines[lastLine + 1];
        final bottomMargin = localStart + next.end == sourceText.length
            ? insets.bottom
            : 0.0;
        if (next.bottom + insets.top + bottomMargin > availableHeight) break;
        lastLine++;
      }
      TextBlock fragmentAt(int line) {
        final end = lines[line].end;
        return _textBlockFragment(
          block,
          localStart,
          localStart + end,
          sourceText.length,
          trailingHyphen: presentation.hasVisibleHyphenAt(end),
        );
      }

      var fragment = fragmentAt(lastLine);
      var fragmentHeight = _measureTextBlockHeight(fragment, contentWidth);
      // A retained terminal newline adds an empty line when rendered alone.
      // Retreat only along complete measured lines, never through a grapheme.
      while (fragmentHeight > availableHeight && lastLine > 0) {
        _forgetTextPresentation(fragment);
        fragment = fragmentAt(--lastLine);
        fragmentHeight = _measureTextBlockHeight(fragment, contentWidth);
      }
      if (fragmentHeight > availableHeight && hasPageContent) {
        _forgetTextPresentation(fragment);
        availableHeight = pageHeight;
        hasPageContent = false;
        startsNewPage = true;
        continue;
      }
      // An oversized line still owns a scrollable page and always advances.
      yield (
        block: fragment,
        height: fragmentHeight,
        startsNewPage: startsNewPage,
      );
      localStart += lines[lastLine].end;
      availableHeight = pageHeight;
      hasPageContent = false;
      startsNewPage = true;
    }
  }

  List<({int end, double bottom})> _textPaginationLines(
    TextPainter painter,
    String plainText,
  ) {
    final metrics = painter.computeLineMetrics();
    final lines = <({int end, double bottom})>[];
    final graphemes = plainText.characters.iterator;
    var graphemeEnd = 0;
    for (var index = 0; index < metrics.length; index++) {
      var end = plainText.length;
      if (index + 1 < metrics.length) {
        final nextLine = metrics[index + 1];
        final position = painter.getPositionForOffset(
          Offset(
            nextLine.left + nextLine.width / 2,
            nextLine.baseline - nextLine.ascent / 2,
          ),
        );
        // The next line's logical start includes any preceding hard break in
        // this slice; getLineBoundary(...).end itself excludes that break.
        end = painter.getLineBoundary(position).start;
      }
      while (graphemeEnd < end && graphemes.moveNext()) {
        graphemeEnd += graphemes.current.length;
      }
      if (end != graphemeEnd || end <= 0) continue;
      final bottom = index + 1 == metrics.length
          ? painter.height
          : metrics[index].baseline + metrics[index].descent;
      if (lines.isNotEmpty && end <= lines.last.end) {
        if (end == lines.last.end) {
          // A trailing source newline has a final empty visual line but no
          // additional UTF-16 units; keep its height with the final slice.
          lines[lines.length - 1] = (end: end, bottom: bottom);
        }
        continue;
      }
      lines.add((end: end, bottom: bottom));
    }
    return lines;
  }

  void _forgetTextPresentation(TextBlock block) {
    _textPresentations.remove(block);
    _presentationWidths.remove(block);
    _paintedText.remove(block);
  }

  TextBlock _textBlockFragment(
    TextBlock block,
    int start,
    int end,
    int totalLength, {
    bool trailingHyphen = false,
  }) {
    if (start == 0 && end == totalLength) return block;
    final insets = _textBlockInsets(block);
    final offsets = _hyphenationFor(block);
    int firstAfter(int boundary) {
      var low = 0;
      var high = offsets.length;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        if (offsets[middle] <= boundary) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      return low;
    }

    final first = firstAfter(start);
    final last = firstAfter(end - 1);
    return TextBlock(
      span: _sliceInlineSpan(block.span, start, end)!,
      type: block.type,
      listIndex: block.listIndex,
      indent: block.indent,
      textAlign: block.textAlign,
      isContinuation: block.isContinuation || start > 0,
      hyphenationOffsets: [
        for (var index = first; index < last; index++) offsets[index] - start,
      ],
      trailingHyphen: end < totalLength && trailingHyphen,
      continuesOnNextPage: end < totalLength,
      margin: EdgeInsets.fromLTRB(
        insets.left - block.indent,
        start == 0 ? insets.top : 0,
        insets.right,
        end == totalLength ? insets.bottom : 0,
      ),
      charStart: block.charStart + start,
      charEnd: block.charStart + end,
    );
  }

  TextPainter _layoutTextBlock(
    TextBlock block,
    double contentWidth, {
    InlineSpan? overrideSpan,
  }) {
    final width = math.max(
      1.0,
      contentWidth - _textBlockInsets(block).horizontal,
    );
    final presentation = _presentationFor(block, width);
    return TextPainter(
      text: TextSpan(
        style: _baseTextStyle,
        children: [overrideSpan ?? presentation.span],
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      textHeightBehavior: const TextHeightBehavior(),
      textAlign: _alignmentFor(block),
      maxLines: presentation.maxLines,
    )..layout(maxWidth: width);
  }

  double _measureTextBlockHeight(
    TextBlock block,
    double contentWidth, {
    InlineSpan? overrideSpan,
  }) {
    final painter = _layoutTextBlock(
      block,
      contentWidth,
      overrideSpan: overrideSpan,
    );
    final height = painter.height + _textBlockInsets(block).vertical;
    painter.dispose();
    return height;
  }

  double _contentOffsetForPosition(
    List<ContentElement> elements,
    int charOffset,
    double contentWidth, {
    double? imageExtent,
  }) {
    var offset = 0.0;
    for (final element in elements) {
      if (charOffset < element.charEnd || identical(element, elements.last)) {
        if (element is TextBlock) {
          final painter = _layoutTextBlock(element, contentWidth);
          final caret = painter.getOffsetForCaret(
            TextPosition(
              offset: _presentationFor(element).toDisplay(
                (charOffset - element.charStart).clamp(
                  0,
                  element.charEnd - element.charStart,
                ),
              ),
            ),
            Rect.zero,
          );
          painter.dispose();
          return offset + _textBlockInsets(element).top + caret.dy;
        }
        if (element is TableBlock) {
          final layout = _layoutTable(element, contentWidth);
          final columnWidth = layout.width / math.max(1, element.columnCount);
          for (final cell in element.cells) {
            if (cell.elements.isEmpty) continue;
            if (charOffset < cell.elements.last.charEnd ||
                identical(cell, element.cells.last)) {
              return offset +
                  layout.rowOffsets[cell.row] +
                  _tableCellInsets.top +
                  _contentOffsetForPosition(
                    cell.elements,
                    charOffset,
                    math.max(
                      1.0,
                      columnWidth * cell.columnSpan -
                          _tableCellInsets.horizontal,
                    ),
                    imageExtent: layout.imageExtent,
                  );
            }
          }
        }
        return offset;
      }
      if (element is ImageBlock && imageExtent == null) {
        final ratio = _imageAspectRatio(element, forLayout: true);
        // An unresolved raster has no intrinsic extent yet. Its decoded size
        // schedules a fresh anchored layout, just as it does inside tables.
        offset +=
            24 +
            (ratio == null
                ? 0
                : math.max(0.0, contentWidth - element.indent) / ratio);
      } else {
        offset += _measureElementHeight(
          element,
          contentWidth,
          imageExtent ?? 0,
        );
      }
    }
    return offset;
  }

  EdgeInsets _textBlockInsets(TextBlock block) {
    final margin = block.type == TextBlockType.paragraph
        ? EdgeInsets.only(
            left: block.margin?.left ?? 0,
            right: block.margin?.right ?? 0,
            bottom: block.continuesOnNextPage
                ? 0
                : widget.settings.paragraphSpacing * widget.settings.fontSize,
          )
        : block.margin ??
              EdgeInsets.only(
                top: block.type == TextBlockType.h1 ? 24 : 4,
                bottom: 8,
              );
    return margin + EdgeInsets.only(left: block.indent);
  }

  static const _tableCellInsets = EdgeInsets.all(8);

  _TableLayout _layoutTable(TableBlock table, double contentWidth) {
    final width = math.max(1.0, contentWidth - table.indent);
    final imageExtent = widget.settings.readingMode == ReadingMode.horizontal
        ? math.max(24.0, _currentPageHeight - _contentInsets().vertical)
        : width;
    final cached = _tableLayouts[table];
    if (cached != null &&
        cached.width == width &&
        cached.imageExtent == imageExtent) {
      return cached;
    }
    final heights = List<double>.filled(
      table.rowCount,
      _tableCellInsets.vertical,
    );
    final columnWidth = width / math.max(1, table.columnCount);
    final cellHeights = <double>[];
    for (final cell in table.cells) {
      final innerWidth = math.max(
        1.0,
        columnWidth * cell.columnSpan - _tableCellInsets.horizontal,
      );
      var height = _tableCellInsets.vertical;
      for (final element in cell.elements) {
        height += _measureElementHeight(element, innerWidth, imageExtent);
      }
      cellHeights.add(height);
      if (cell.rowSpan == 1) {
        heights[cell.row] = math.max(heights[cell.row], height);
      }
    }
    for (var index = 0; index < table.cells.length; index++) {
      final cell = table.cells[index];
      if (cell.rowSpan == 1) continue;
      var available = 0.0;
      for (var row = cell.row; row < cell.row + cell.rowSpan; row++) {
        available += heights[row];
      }
      final extra = (cellHeights[index] - available) / cell.rowSpan;
      if (extra > 0) {
        for (var row = cell.row; row < cell.row + cell.rowSpan; row++) {
          heights[row] += extra;
        }
      }
    }
    final offsets = <double>[0];
    for (final height in heights) {
      offsets.add(offsets.last + height);
    }
    final layout = _TableLayout(width, imageExtent, offsets);
    _tableLayouts[table] = layout;
    return layout;
  }

  List<ContentElement> _splitTableForPagination(
    TableBlock table,
    double contentWidth,
    double contentHeight,
  ) {
    final layout = _layoutTable(table, contentWidth);
    if (layout.height <= contentHeight || table.rowCount == 0) return [table];
    final chunks = <ContentElement>[];
    final rowEnds = List<int>.generate(table.rowCount, (row) => row + 1);
    for (final cell in table.cells) {
      rowEnds[cell.row] = math.max(rowEnds[cell.row], cell.row + cell.rowSpan);
    }
    final cellStarts = List<int>.filled(table.rowCount + 1, 0);
    var nextCell = 0;
    for (var row = 0; row <= table.rowCount; row++) {
      while (nextCell < table.cells.length && table.cells[nextCell].row < row) {
        nextCell++;
      }
      cellStarts[row] = nextCell;
    }
    var chunkStart = 0;
    var groupStart = 0;
    while (groupStart < table.rowCount) {
      var groupEnd = groupStart + 1;
      // Extending the boundary can encounter another spanning cell.
      for (var row = groupStart; row < groupEnd; row++) {
        groupEnd = math.max(groupEnd, rowEnds[row]);
      }
      if (groupStart > chunkStart &&
          layout.rowOffsets[groupEnd] - layout.rowOffsets[chunkStart] >
              contentHeight) {
        chunks.add(
          _tableRowSlice(table, chunkStart, groupStart, layout, cellStarts),
        );
        chunkStart = groupStart;
      }
      groupStart = groupEnd;
    }
    chunks.add(
      _tableRowSlice(table, chunkStart, table.rowCount, layout, cellStarts),
    );
    return chunks;
  }

  TableBlock _tableRowSlice(
    TableBlock table,
    int start,
    int end,
    _TableLayout layout,
    List<int> cellStarts,
  ) {
    final cells = <TableCellContent>[
      for (final cell in table.cells.getRange(
        cellStarts[start],
        cellStarts[end],
      ))
        TableCellContent(
          row: cell.row - start,
          column: cell.column,
          rowSpan: cell.rowSpan,
          columnSpan: cell.columnSpan,
          elements: cell.elements,
        ),
    ];
    ContentElement? first;
    ContentElement? last;
    for (final cell in cells) {
      for (final element in cell.elements) {
        first ??= element;
        last = element;
      }
    }
    final chunk = TableBlock(
      rowCount: end - start,
      columnCount: table.columnCount,
      cells: cells,
      indent: table.indent,
      charStart: first?.charStart ?? table.charStart,
      charEnd: last?.charEnd ?? table.charStart,
    );
    _tableLayouts[chunk] = _TableLayout(layout.width, layout.imageExtent, [
      for (var row = start; row <= end; row++)
        layout.rowOffsets[row] - layout.rowOffsets[start],
    ]);
    return chunk;
  }

  InlineSpan? _sliceInlineSpan(InlineSpan span, int start, int end) {
    if (start >= end || span is! TextSpan) {
      return null;
    }

    final text = span.text ?? '';
    final hasChildren = span.children != null && span.children!.isNotEmpty;

    if (!hasChildren) {
      final clampedStart = start.clamp(0, text.length).toInt();
      final clampedEnd = end.clamp(0, text.length).toInt();
      if (clampedStart >= clampedEnd) {
        return null;
      }

      return TextSpan(
        text: text.substring(clampedStart, clampedEnd),
        style: span.style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        onEnter: span.onEnter,
        onExit: span.onExit,
        locale: span.locale,
        spellOut: span.spellOut,
      );
    }

    final children = <InlineSpan>[];
    var offset = 0;

    if (text.isNotEmpty) {
      final textStart = start.clamp(0, text.length).toInt();
      final textEnd = end.clamp(0, text.length).toInt();
      if (textStart < textEnd) {
        children.add(
          TextSpan(
            text: text.substring(textStart, textEnd),
            style: span.style,
            recognizer: span.recognizer,
            mouseCursor: span.mouseCursor,
            onEnter: span.onEnter,
            onExit: span.onExit,
            locale: span.locale,
            spellOut: span.spellOut,
          ),
        );
      }
      offset = text.length;
    }

    for (final child in span.children!) {
      final childLength = _inlineSpanLength(child);
      final childStart = math.max(0, start - offset);
      final childEnd = math.min(childLength, end - offset);

      if (childStart < childEnd) {
        final slicedChild = _sliceInlineSpan(child, childStart, childEnd);
        if (slicedChild != null) {
          children.add(slicedChild);
        }
      }

      offset += childLength;
      if (offset >= end) {
        break;
      }
    }

    if (children.isEmpty) {
      return null;
    }

    return TextSpan(
      style: span.style,
      recognizer: span.recognizer,
      mouseCursor: span.mouseCursor,
      onEnter: span.onEnter,
      onExit: span.onExit,
      locale: span.locale,
      spellOut: span.spellOut,
      children: children,
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    _scheduleSelectionAnchor();
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_waitingForRestoreIndex) {
          return ColoredBox(
            color: Color(widget.settings.backgroundColor),
            child: Center(child: CircularProgressIndicator(color: _textColor)),
          );
        }
        final viewportSize = constraints.biggest;
        if (_lastViewportSize != null && _lastViewportSize != viewportSize) {
          if (widget.settings.readingMode == ReadingMode.horizontal) {
            _retainVisiblePagination();
          }
          _pendingRestore ??= _captureLocation(widget.settings.readingMode);
          _clearPageTurn();
          _hasActiveSelection = false;
          _activeSelectionScope = null;
          _layoutGeneration++;
        }
        _lastViewportSize = viewportSize;
        if (MediaQuery.disableAnimationsOf(context) && _pageTurnImage != null) {
          _clearPageTurn();
        }

        final paddingH = widget.settings.horizontalPadding;
        final content = Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: (_) {
            _cancelHighlightTap();
            _pointerDownPos = null;
            _pointerDownTime = null;
            _pointerDownKind = null;
            _onTouchHorizontalDragCancel();
          },
          onPointerSignal: _onPointerSignal,
          onPointerPanZoomUpdate: _onPointerPanZoomUpdate,
          child: Container(
            key: _viewportKey,
            color: Color(widget.settings.backgroundColor),
            child: widget.settings.readingMode == ReadingMode.vertical
                ? _buildVerticalMode(paddingH, constraints)
                : _buildHorizontalMode(paddingH, constraints),
          ),
        );

        return content;
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Vertical mode
  // ---------------------------------------------------------------------------

  double _effectivePadding(double pageWidth, double requested) {
    final readableWidth = math.min(160.0, pageWidth);
    return requested.clamp(0.0, math.max(0.0, (pageWidth - readableWidth) / 2));
  }

  _VerticalLayout _verticalLayoutFor(double contentWidth, double topInset) {
    final previous = _verticalLayout;
    if (previous != null && previous.generation == _layoutGeneration) {
      return previous;
    }
    final pending =
        _pendingRestore ??
        _logicalLocation ??
        EpubLocation.fromPosition(chapterIndex: 0, hasExactCharOffset: true);
    final target = widget.epub.chapters.isEmpty
        ? null
        : _restoreTarget(pending);
    final chapter = target?.chapterIndex ?? 0;
    if (target != null) _parseChapter(chapter);
    final elements = _parsedChapters[chapter] ?? const <ContentElement>[];
    final legacyOffset = _legacyPixelOffset(pending);
    final parts = <List<ContentElement>>[];
    // Preserve legacy pixel offsets against the original chapter geometry.
    // Exact UTF-16 positions need measure only their small containing range.
    if (legacyOffset != null || elements.isEmpty) {
      parts.add(elements);
    } else {
      var start = 0;
      for (var end = 1; end <= elements.length; end++) {
        final length = elements[end - 1].charEnd - elements[start].charStart;
        if (end == elements.length || end - start >= 8 || length >= 1200) {
          parts.add(
            start == 0 && end == elements.length
                ? elements
                : elements.sublist(start, end),
          );
          start = end;
        }
      }
    }
    var partIndex = 0;
    if (target != null) {
      while (partIndex + 1 < parts.length &&
          target.charOffset >= parts[partIndex].last.charEnd) {
        partIndex++;
      }
    }
    final targetOffset = target == null
        ? 0.0
        : legacyOffset ??
              _contentOffsetForPosition(
                parts[partIndex],
                target.charOffset,
                contentWidth,
              );
    final layout = _VerticalLayout(
      generation: _layoutGeneration,
      chapterIndex: chapter,
      parts: parts,
      initialIndex: chapter + partIndex,
      // At index zero the forward sliver already supplies the top space.
      // For a later item, a negative offset reveals the preceding content.
      initialOffset:
          targetOffset - (chapter == 0 && partIndex == 0 ? 0 : topInset),
    );
    _verticalLayout = layout;
    return layout;
  }

  Widget _buildVerticalMode(double paddingH, BoxConstraints constraints) {
    _scheduleRestore();

    final availableWidth = constraints.maxWidth;
    final contentInsets = _contentInsets();

    // Cap the page, not its content: the margin control still applies inside.
    final maxContentWidth = math.min(availableWidth, 800.0);
    paddingH = _effectivePadding(maxContentWidth, paddingH);
    if (_pendingRestore != null) _verticalUserScroll = false;
    final layout = _verticalLayoutFor(
      maxContentWidth - paddingH * 2,
      contentInsets.top,
    );

    return Center(
      child: SizedBox(
        width: maxContentWidth,
        child: _buildSelectionArea(
          onSelectionChanged: _handleSelectionChanged,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onVerticalScrollNotification,
            child: _VerticalViewport(
              key: ValueKey(_layoutGeneration),
              layout: layout,
              padding: EdgeInsets.fromLTRB(
                paddingH,
                contentInsets.top,
                paddingH,
                contentInsets.bottom,
              ),
              itemCount: widget.epub.chapters.isEmpty
                  ? 0
                  : widget.epub.chapters.length + layout.parts.length - 1,
              itemBuilder: (context, index) {
                final part = index - layout.chapterIndex;
                final inParts = part >= 0 && part < layout.parts.length;
                final chapter = index < layout.chapterIndex
                    ? index
                    : inParts
                    ? layout.chapterIndex
                    : index - layout.parts.length + 1;
                if (!inParts) _parseChapter(chapter);
                final elements = inParts
                    ? layout.parts[part]
                    : _parsedChapters[chapter]!;
                return _buildSelectableScope(
                  chapterIndex: chapter,
                  elements: elements,
                  builder: (scope) =>
                      _buildChapterContent(elements, chapter, scope),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Horizontal mode: paginated with optional dual-page spread
  // ---------------------------------------------------------------------------

  Widget _buildHorizontalMode(double paddingH, BoxConstraints constraints) {
    if (!constraints.hasBoundedWidth ||
        !constraints.hasBoundedHeight ||
        !constraints.maxWidth.isFinite ||
        !constraints.maxHeight.isFinite ||
        constraints.maxWidth <= 0 ||
        constraints.maxHeight <= 0) {
      return const SizedBox.shrink();
    }

    final availableWidth = constraints.maxWidth;
    final insets = _contentInsets();
    final fraction = widget.settings.pageHeightFraction.clamp(
      ReaderSettings.minPageHeightFraction,
      ReaderSettings.maxPageHeightFraction,
    );
    final minimumHeight =
        insets.vertical + widget.settings.fontSize * widget.settings.lineHeight;
    final availableHeight = (constraints.maxHeight * fraction)
        .clamp(
          math.min(minimumHeight, constraints.maxHeight),
          constraints.maxHeight,
        )
        .toDouble();
    _currentPageHeight = availableHeight;
    final mediaQuery = MediaQuery.maybeOf(context);
    final shortestSide =
        mediaQuery?.size.shortestSide ??
        math.min(availableWidth, availableHeight);
    final isMobilePhone =
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        shortestSide < 600;

    final minPageWidth = 400.0;
    final gapFraction = 0.04;
    final gapWidth = availableWidth * gapFraction;
    _isDualPage =
        !isMobilePhone &&
        widget.settings.enableDualPageSpread &&
        (availableWidth - gapWidth) / 2 >= minPageWidth;

    double pageWidth;
    if (_isDualPage) {
      pageWidth = (availableWidth - gapWidth) / 2;
    } else {
      pageWidth = math.min(availableWidth, 800.0);
    }

    paddingH = _effectivePadding(pageWidth, paddingH);

    _paginate(pageWidth, availableHeight, paddingH);
    if (widget.epub.chapters.isEmpty) {
      _scheduleRestore();
      return const SizedBox.shrink();
    }
    final restore = _pendingRestore;
    Widget pendingPage() {
      final retained = _retainedPagination;
      if (retained == null) {
        return Center(child: CircularProgressIndicator(color: _textColor));
      }
      final retainedSize = retained.geometry.$1;
      final retainedWidth = retained.dualPage
          ? 2 * retainedSize.width / (1 - gapFraction)
          : retainedSize.width;
      // Reusing the narrower constraints would rewrap the old page with its
      // old margins, hiding the saved passage before pagination catches up.
      return FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: retainedWidth,
          height: retainedSize.height,
          child: IgnorePointer(
            child: _buildHorizontalPages(
              0,
              retained.geometry.$2.left,
              retainedWidth,
              retainedSize.height,
              retainedSize.width,
              retained.dualPage ? retainedWidth * gapFraction : 0,
              retained: retained,
            ),
          ),
        ),
      );
    }

    if (restore != null) {
      final target = _restoreTarget(restore);
      if (!_paginationReadyFor(target)) {
        return pendingPage();
      }
      final page = _pageIndexForLocation(target);
      if (page != null) {
        _currentPageIndex = _isDualPage ? (page ~/ 2) * 2 : page;
      }
      _scheduleRestore();
    }
    _retainedPagination = null;
    _schedulePaginatedPageReport();
    if (_paginatedPages.isEmpty) return const SizedBox.shrink();

    _currentPageIndex = _currentPageIndex.clamp(0, _paginatedPages.length - 1);
    if (_isDualPage) {
      _currentPageIndex = (_currentPageIndex ~/ 2) * 2;
    }

    final background = Color(widget.settings.backgroundColor);
    final image = _pageTurnImage;
    final target = _pageTurnTargetIndex;
    return Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        height: availableHeight,
        child: Focus(
          autofocus: true,
          onKeyEvent: _onKeyEvent,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(
                  excluding: image != null,
                  child: IgnorePointer(
                    ignoring: image != null,
                    child: RepaintBoundary(
                      key: _pageBoundaryKey,
                      child: ColoredBox(
                        color: background,
                        child: _buildHorizontalPages(
                          _currentPageIndex,
                          paddingH,
                          availableWidth,
                          availableHeight,
                          pageWidth,
                          gapWidth,
                        ),
                      ),
                    ),
                  ),
                ),
                if (image != null && target != null)
                  Positioned.fill(
                    child: ExcludeSemantics(
                      child: IgnorePointer(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            foregroundPainter: PageCurlPainter(
                              page: image,
                              destinationPage: _pageTurnDestinationImage,
                              progress: _pageTurnController,
                              forward: _pageTurnForward,
                              paperColor: background,
                              dualPage: _isDualPage,
                              verticalBias: _pageTurnVerticalBias,
                            ),
                            child: RepaintBoundary(
                              key: _destinationBoundaryKey,
                              child: ColoredBox(
                                color: background,
                                child: _buildHorizontalPages(
                                  target,
                                  paddingH,
                                  availableWidth,
                                  availableHeight,
                                  pageWidth,
                                  gapWidth,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHorizontalPages(
    int index,
    double paddingH,
    double availableWidth,
    double availableHeight,
    double pageWidth,
    double gapWidth, {
    _VisiblePagination? retained,
  }) {
    final pages = retained?.pages ?? _paginatedPages;
    if (retained?.dualPage ?? _isDualPage) {
      final leftIdx = index;
      final rightIdx = leftIdx + 1;

      final dividerColor = _textColor.withAlpha(30);

      return SizedBox(
        key: ValueKey((
          'spread',
          pages[leftIdx].chapterIndex,
          pages[leftIdx].pageIndex,
        )),
        width: availableWidth,
        height: availableHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _buildPageWidget(
                pages[leftIdx],
                paddingH,
                retained: retained,
              ),
            ),
            SizedBox(
              width: gapWidth,
              child: Center(
                child: Container(
                  width: 1,
                  height: availableHeight * 0.8,
                  color: dividerColor,
                ),
              ),
            ),
            Expanded(
              child: rightIdx < pages.length
                  ? _buildPageWidget(
                      pages[rightIdx],
                      paddingH,
                      retained: retained,
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
    } else {
      return Align(
        key: ValueKey((
          'page',
          pages[index].chapterIndex,
          pages[index].pageIndex,
        )),
        alignment: Alignment.center,
        child: SizedBox(
          width: pageWidth,
          height: availableHeight,
          child: _buildPageWidget(pages[index], paddingH, retained: retained),
        ),
      );
    }
  }

  Widget _buildPageWidget(
    _PageInfo page,
    double paddingH, {
    _VisiblePagination? retained,
  }) {
    final geometry = retained?.geometry ?? _lastPaginationGeometry!;
    final contentInsets = geometry.$2;
    return ClipRect(
      key: ValueKey((
        _layoutGeneration,
        page.chapterIndex,
        page.pageIndex,
        geometry,
      )),
      child: _buildSelectableScope(
        chapterIndex: page.chapterIndex,
        elements: page.elements,
        ownSelectionArea: true,
        builder: (scope) {
          if (scope.pageScrollController == null) {
            var initialOffset = 0.0;
            final restore = _pendingRestore;
            if (restore != null && retained == null) {
              final target = _restoreTarget(restore);
              if (target.chapterIndex == page.chapterIndex &&
                  target.charOffset >= page.charStart &&
                  (target.charOffset < page.charEnd ||
                      target.charOffset == _chapterWeight(page.chapterIndex))) {
                final contentHeight =
                    geometry.$1.height - contentInsets.vertical;
                final targetY = _contentOffsetForPosition(
                  page.elements,
                  target.charOffset,
                  geometry.$1.width - paddingH * 2,
                  imageExtent: contentHeight,
                );
                if (targetY >= contentHeight) initialOffset = targetY;
              }
            }
            scope.pageScrollController = ScrollController(
              initialScrollOffset: initialOffset,
            )..addListener(() => _onHorizontalPageScroll(scope));
          }
          scope.pageScrollKey ??= GlobalKey();
          return Padding(
            padding: EdgeInsets.fromLTRB(
              paddingH,
              contentInsets.top,
              paddingH,
              contentInsets.bottom,
            ),
            child: SingleChildScrollView(
              key: scope.pageScrollKey,
              controller: scope.pageScrollController,
              primary: false,
              child: _buildChapterContent(
                page.elements,
                page.chapterIndex,
                scope,
              ),
            ),
          );
        },
      ),
    );
  }

  EdgeInsets _contentInsets() {
    final safeTop = MediaQuery.maybeOf(context)?.padding.top ?? 0;
    final top = widget.settings.readingMode == ReadingMode.horizontal
        ? widget.paginatedTopPadding
        : null;
    final insets = EdgeInsets.only(
      top: top ?? 24 + math.min(safeTop, 12.0),
      bottom: 24,
    );
    final height = _lastViewportSize?.height;
    if (widget.settings.readingMode != ReadingMode.horizontal ||
        height == null ||
        !height.isFinite) {
      return insets;
    }
    final lineHeight = widget.settings.fontSize * widget.settings.lineHeight;
    final available = math.max(0.0, height - lineHeight);
    if (insets.vertical <= available) return insets;
    return insets * (available / insets.vertical);
  }

  Widget _buildSelectionArea({
    required ValueChanged<SelectedContent?> onSelectionChanged,
    required Widget child,
  }) {
    return SelectionArea(
      onSelectionChanged: onSelectionChanged,
      contextMenuBuilder: (context, selectableRegionState) {
        return const SizedBox.shrink();
      },
      // Inside SelectionArea so its touch-drag selection recognizer cannot
      // claim horizontal swipes first. Long press and mouse selection keep
      // their native recognizers; the inner vertical scroll view still wins
      // vertical drags on oversized content.
      child: widget.settings.readingMode == ReadingMode.horizontal
          ? GestureDetector(
              behavior: HitTestBehavior.translucent,
              dragStartBehavior: DragStartBehavior.down,
              supportedDevices: const {
                PointerDeviceKind.touch,
                PointerDeviceKind.stylus,
                PointerDeviceKind.invertedStylus,
              },
              onHorizontalDragStart: _onTouchHorizontalDragStart,
              onHorizontalDragUpdate: _onTouchHorizontalDragUpdate,
              onHorizontalDragEnd: _onTouchHorizontalDragEnd,
              onHorizontalDragCancel: _onTouchHorizontalDragCancel,
              child: child,
            )
          : child,
    );
  }

  Widget _buildSelectableScope({
    required int chapterIndex,
    required List<ContentElement> elements,
    required Widget Function(_SelectionScopeData) builder,
    bool ownSelectionArea = false,
  }) {
    return _MountedContentScope(
      chapterIndex: chapterIndex,
      elements: elements,
      onMount: (scope) {
        _selectionScopes.add(scope);
        scope.selectionDelegate
          ..onSelectionEvent = ((event, result) =>
              _selectionEvent(scope, event, result))
          ..addListener(_scheduleSelectionAnchor);
      },
      onUnmount: (scope) {
        scope.selectionDelegate
          ..onSelectionEvent = null
          ..removeListener(_scheduleSelectionAnchor);
        _selectionScopes.remove(scope);
        if (identical(_activeSelectionScope, scope)) {
          _activeSelectionScope = null;
        }
        _scheduleSelectionAnchor();
      },
      builder: (scope) {
        final child = builder(scope);
        return ownSelectionArea
            ? _buildSelectionArea(
                onSelectionChanged: (content) => _handleScopedSelectionChanged(
                  scope: scope,
                  chapterIndex: chapterIndex,
                  elements: elements,
                  content: content,
                ),
                child: child,
              )
            : child;
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Content rendering
  // ---------------------------------------------------------------------------

  Widget _buildChapterContent(
    List<ContentElement> elements,
    int chapterIndex,
    _SelectionScopeData scope,
  ) {
    if (elements.isEmpty) {
      return Center(
        child: Text(
          'No content available.',
          style: TextStyle(color: _textColor),
        ),
      );
    }

    return SelectionContainer(
      key: scope.contentKey,
      delegate: scope.selectionDelegate,
      child: _buildElements(elements, chapterIndex, scope),
    );
  }

  Widget _buildElements(
    List<ContentElement> elements,
    int chapterIndex,
    _SelectionScopeData scope, {
    double? imageExtent,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final element in elements)
          _buildElement(element, chapterIndex, scope, imageExtent: imageExtent),
      ],
    );
  }

  Widget _buildElement(
    ContentElement element,
    int chapterIndex,
    _SelectionScopeData scope, {
    double? imageExtent,
  }) {
    // A table and its first cell share an offset; only leaves own render keys.
    if (element is TableBlock) {
      return _buildTable(element, chapterIndex, scope);
    }
    final Widget child;
    if (element is TextBlock) {
      child = _buildTextBlock(element, chapterIndex, scope);
    } else if (element is ImageBlock) {
      child = _buildImageBlock(element, scope, imageExtent: imageExtent);
    } else {
      child = _buildDividerBlock();
    }
    return KeyedSubtree(
      key: scope.elementKeys.putIfAbsent(element.charStart, () => GlobalKey()),
      child: child,
    );
  }

  Widget _buildTable(
    TableBlock table,
    int chapterIndex,
    _SelectionScopeData scope,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = _layoutTable(table, constraints.maxWidth);
        final columnWidth = layout.width / math.max(1, table.columnCount);
        final borderColor = _textColor.withAlpha(100);
        return Padding(
          padding: EdgeInsets.only(left: table.indent),
          child: SizedBox(
            width: layout.width,
            height: layout.height,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final cell in table.cells)
                  Positioned(
                    left: cell.column * columnWidth,
                    top: layout.rowOffsets[cell.row],
                    width: cell.columnSpan * columnWidth,
                    height:
                        layout.rowOffsets[cell.row + cell.rowSpan] -
                        layout.rowOffsets[cell.row],
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: borderColor, width: 0.5),
                      ),
                      child: Padding(
                        padding: _tableCellInsets,
                        child: _buildElements(
                          cell.elements,
                          chapterIndex,
                          scope,
                          imageExtent: layout.imageExtent,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTextBlock(
    TextBlock block,
    int chapterIndex,
    _SelectionScopeData scope,
  ) {
    scope.textEnds[block.charStart] = block.charEnd;
    return LayoutBuilder(
      builder: (context, constraints) {
        final presentation = _presentationFor(
          block,
          math.max(
            1.0,
            constraints.maxWidth - _textBlockInsets(block).horizontal,
          ),
        );
        final painted = _paintedText.putIfAbsent(block, () {
          final highlighted = applyHighlightRanges(
            block.span,
            block.charStart,
            _highlightsByChapter[chapterIndex] ?? const [],
          );
          final colored = applyReaderPalette(
            highlighted,
            block.charStart,
            _textColor,
            _linkColor,
            [
              for (final link
                  in _chapterLinks[chapterIndex] ?? const <ContentLink>[])
                (link.startOffset, link.endOffset),
            ],
          );
          return ReaderTextPresentation(
            reuseCoordinates: presentation,
            baseStyle: _baseTextStyle,
            source: colored,
            hyphenationOffsets: presentation.hyphenationOffsets,
            firstLineIndent:
                block.type == TextBlockType.paragraph && !block.isContinuation
                ? widget.settings.paragraphIndent * widget.settings.fontSize
                : 0,
            trailingHyphen: block.trailingHyphen,
            continuationWidth: presentation.continuationWidth,
          ).span;
        });
        final previousRegistrar = scope.textRegistrars[block.charStart];
        if (!identical(previousRegistrar?.presentation, presentation)) {
          scope.textRegistrars[block.charStart] = _SourceOrderRegistrar(
            scope.selectionDelegate,
            block.charStart,
            presentation,
          );
        }

        // Use Text.rich instead of RichText — Text.rich automatically registers
        // with SelectionArea via its build context, enabling text selection.
        // RichText created directly doesn't look up the SelectionRegistrar.
        return SelectionRegistrarScope(
          registrar: scope.textRegistrars[block.charStart]!,
          child: Padding(
            padding: _textBlockInsets(block),
            child: Text.rich(
              painted,
              key: scope.textKeys.putIfAbsent(
                block.charStart,
                () => GlobalKey(),
              ),
              style: _baseTextStyle,
              textDirection: TextDirection.ltr,
              textHeightBehavior: const TextHeightBehavior(),
              textAlign: _alignmentFor(block),
              maxLines: presentation.maxLines,
              textScaler: TextScaler.noScaling,
              selectionColor: _selectionColor,
            ),
          ),
        );
      },
    );
  }

  _RasterImageData _rasterImage(ImageBlock block, {bool decode = true}) {
    final data = _rasterImages.putIfAbsent(
      block.bytes,
      () => _RasterImageData(block.bytes),
    );
    if (!decode || data.resolved) return data;
    data.resolved = true;
    data.stream = data.provider.resolve(createLocalImageConfiguration(context));
    data.listener = ImageStreamListener(
      (info, synchronousCall) {
        final previousRatio = data.aspectRatio;
        data.aspectRatio = info.image.width / info.image.height;
        info.dispose();
        data.stopListening();
        if (data.layoutPending && previousRatio != data.aspectRatio) {
          _scheduleImageLayout();
        }
      },
      onError: (Object error, StackTrace? stack) {
        data.stopListening();
        if (data.layoutPending) _schedulePaginatedPageReport();
      },
    );
    data.stream!.addListener(data.listener!);
    return data;
  }

  double? _imageAspectRatio(
    ImageBlock block, {
    bool forLayout = false,
    bool painted = false,
  }) {
    if (block.isSvg || (!painted && block.aspectRatio != null)) {
      return block.aspectRatio;
    }
    final data = _rasterImage(block, decode: false);
    if (forLayout) data.layoutPending = true;
    // Unvisited images use the same fallback as rendering until first needed.
    // Counting must not fill the image cache with decoded off-screen bitmaps.
    if (data.aspectRatio == null && !_countingPages) _rasterImage(block);
    return data.aspectRatio;
  }

  void _scheduleImageLayout() {
    if (_imageLayoutScheduled || !mounted) return;
    _imageLayoutScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _imageLayoutScheduled = false;
      if (!mounted) return;
      if (_pageTurnImage != null) {
        _imageLayoutDeferred = true;
        return;
      }
      _retainVisiblePagination();
      _pendingRestore ??= _captureLocation(widget.settings.readingMode);
      _clearPageTurn();
      setState(() {
        _tableLayouts.clear();
        _invalidatePagination();
        _hasActiveSelection = false;
        _layoutGeneration++;
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  double _imageHeight(
    ImageBlock block,
    double contentWidth,
    double imageExtent,
  ) {
    final ratio = _imageAspectRatio(block, forLayout: true);
    final maxHeight = math.max(0.0, imageExtent - 24);
    return 24 +
        (ratio == null
            ? maxHeight
            : math.min(
                math.max(0.0, contentWidth - block.indent) / ratio,
                maxHeight,
              ));
  }

  Widget _buildImageBlock(
    ImageBlock block,
    _SelectionScopeData scope, {
    double? imageExtent,
  }) {
    final availableHeight =
        imageExtent ??
        (widget.settings.readingMode == ReadingMode.horizontal
            ? _currentPageHeight - _contentInsets().vertical
            : null);
    final maxImgHeight = availableHeight == null
        ? double.infinity
        : math.max(0.0, availableHeight - 24);
    final ratio = _imageAspectRatio(block);
    return Padding(
      padding: EdgeInsets.only(top: 12, bottom: 12, left: block.indent),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SizedBox(
            key: scope.imageKeys.putIfAbsent(
              block.charStart,
              () => GlobalKey(),
            ),
            height: ratio == null
                ? null
                : math.min(constraints.maxWidth / ratio, maxImgHeight),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxImgHeight),
              child: block.isSvg
                  ? SvgPicture.memory(block.bytes, fit: BoxFit.contain)
                  : Image(
                      image: _rasterImage(block).provider,
                      fit: BoxFit.contain,
                    ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildDividerBlock() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Divider(color: _textColor.withAlpha(60), thickness: 1, height: 1),
    );
  }

  void _handleScopedSelectionChanged({
    required _SelectionScopeData scope,
    required int chapterIndex,
    required List<ContentElement> elements,
    required SelectedContent? content,
  }) {
    _scheduleSelectionAnchor();
    final selectedText = content?.plainText.trim() ?? '';
    _hasActiveSelection = selectedText.isNotEmpty;

    if (selectedText.isEmpty) {
      widget.onTextSelected?.call('', '');
      return;
    }

    final range = scope.selectionDelegate.getSelection();
    if (range == null) {
      widget.onTextSelected?.call('', '');
      return;
    }

    final offsets = _mapSelectionRangeToChapterOffsets(elements, range);
    if (offsets == null) {
      widget.onTextSelected?.call('', '');
      return;
    }

    final chapterWeight = _chapterWeight(chapterIndex);
    final startOffset = offsets.$1;
    final endOffset = offsets.$2;
    final scrollFraction = chapterWeight > 0
        ? (startOffset / chapterWeight).clamp(0.0, 1.0)
        : 0.0;

    final location = EpubLocation.fromPosition(
      hasExactCharOffset: true,
      chapterIndex: chapterIndex,
      charOffset: startOffset,
      scrollFraction: scrollFraction,
      startOffset: startOffset,
      endOffset: endOffset,
    );

    widget.onTextSelected?.call(selectedText, location.toJson());
  }

  int _inlineSpanLength(InlineSpan span) {
    if (span is TextSpan) {
      final ownLength = span.text?.length ?? 0;
      final childrenLength =
          span.children?.fold<int>(
            0,
            (sum, child) => sum + _inlineSpanLength(child),
          ) ??
          0;
      return ownLength + childrenLength;
    }
    return 1;
  }

  ({int chapterIndex, int startOffset, int endOffset})?
  _resolveSelectionRange() {
    int? chapter;
    int? start;
    int? end;
    for (final scope in _selectionScopes) {
      if (chapter != null && scope.chapterIndex != chapter) continue;
      final range = scope.selectionDelegate.getSelection();
      if (range == null) continue;

      final offsets = _mapSelectionRangeToChapterOffsets(scope.elements, range);
      if (offsets == null) continue;
      chapter = scope.chapterIndex;
      start = start == null ? offsets.$1 : math.min(start, offsets.$1);
      end = end == null ? offsets.$2 : math.max(end, offsets.$2);
    }
    if (chapter == null || start == null || end == null) return null;
    return (chapterIndex: chapter, startOffset: start, endOffset: end);
  }

  (int, int)? _mapSelectionRangeToChapterOffsets(
    List<ContentElement> elements,
    SelectedContentRange range,
  ) {
    final textBlocks = contentLeaves(
      elements,
    ).whereType<TextBlock>().toList(growable: false);
    if (textBlocks.isEmpty) return null;

    final startOffset = _mapLocalOffsetToChapterOffset(
      range.startOffset,
      textBlocks,
    );
    final endOffset = _mapLocalOffsetToChapterOffset(
      range.endOffset,
      textBlocks,
    );

    return (math.min(startOffset, endOffset), math.max(startOffset, endOffset));
  }

  int _mapLocalOffsetToChapterOffset(
    int localOffset,
    List<TextBlock> textBlocks,
  ) {
    var accumulatedLength = 0;

    for (int index = 0; index < textBlocks.length; index++) {
      final block = textBlocks[index];
      final blockLength = math.max(0, block.charEnd - block.charStart);
      final blockEnd = accumulatedLength + blockLength;

      if (localOffset < blockEnd) {
        return block.charStart + (localOffset - accumulatedLength);
      }

      if (localOffset == blockEnd) {
        if (index == textBlocks.length - 1) {
          return block.charEnd;
        }
        return textBlocks[index + 1].charStart;
      }

      accumulatedLength = blockEnd;
    }

    return textBlocks.last.charEnd;
  }
}
