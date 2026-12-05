import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';

import 'pdf_reader_location.dart';

/// Native PDF viewer with durable text-selection locations and highlights.
class PdfViewerWidget extends StatefulWidget {
  final Uint8List data;
  final PdfReaderLocation? initialLocation;
  final Color backgroundColor;
  final PdfViewerController? controller;
  final void Function(int page, int totalPages)? onPageChanged;
  final void Function(PdfDocument document)? onDocumentLoaded;
  final void Function(String text, String location)? onTextSelected;

  /// The visible active selection edge in global logical coordinates.
  ///
  /// Reports a narrow rectangle spanning only the active text line, or null
  /// when that edge is off-screen or there is no selection. Updates after
  /// layout/paint, independently of text changes, including scroll and zoom.
  final ValueChanged<Rect?>? onSelectionAnchorChanged;
  final VoidCallback? onCenterTapped;

  /// Opens saved editable highlights at their tapped visible text line.
  /// Links and native multi-click selection retain precedence.
  final void Function(String highlightId, Rect anchor)? onHighlightTapped;
  final List<Map<String, dynamic>> highlights;

  const PdfViewerWidget({
    super.key,
    required this.data,
    this.initialLocation,
    this.backgroundColor = Colors.white,
    this.controller,
    this.onPageChanged,
    this.onDocumentLoaded,
    this.onTextSelected,
    this.onSelectionAnchorChanged,
    this.onCenterTapped,
    this.onHighlightTapped,
    this.highlights = const [],
  });

  @override
  State<PdfViewerWidget> createState() => _PdfViewerWidgetState();
}

class _PdfViewerWidgetState extends State<PdfViewerWidget> {
  late PdfViewerController _controller;
  late PdfDocumentRefData _documentRef;
  late Object _viewerIdentity;
  int _totalPages = 0;
  bool _initialLocationApplied = false;
  String? _lastSelection;
  Map<int, List<_PageHighlight>> _highlightsByPage = const {};
  late final _selectionDelegate = _PdfTextSelectionDelegate(
    onSelectionEvent: _onSelectionGeometryChanged,
  );
  PdfViewerController? _observedController;
  bool _anchorScheduled = false;
  bool _anchorReported = false;
  Rect? _lastAnchor;
  bool _selectionGeometryDirty = true;
  final _pressedPointers = <int>{};
  PointerDownEvent? _tapStart;
  Duration? _previousTapUpTime;
  Offset? _previousTapPosition;
  bool _multiTap = false;
  Timer? _pendingTap;
  int _tapGeneration = 0;
  Offset? _trackpadDocumentFocalPoint;
  double _trackpadStartZoom = 1;

  @override
  void initState() {
    super.initState();
    _selectionDelegate.addListener(_onSelectionGeometryChanged);
    _resetViewer();
    _readHighlights();
  }

  @override
  void didUpdateWidget(covariant PdfViewerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data) ||
        oldWidget.controller != widget.controller) {
      _resetViewer();
    }
    if (!identical(oldWidget.highlights, widget.highlights)) _readHighlights();
    if (oldWidget.onSelectionAnchorChanged != widget.onSelectionAnchorChanged) {
      _anchorReported = false;
      _scheduleSelectionAnchor();
    }
  }

  void _resetViewer() {
    _cancelObservedTap();
    _selectionDelegate.resetEdges();
    _pressedPointers.clear();
    _trackpadDocumentFocalPoint = null;
    _observedController?.removeListener(_scheduleSelectionAnchor);
    _controller = widget.controller ?? PdfViewerController();
    _observedController = _controller;
    _controller.addListener(_scheduleSelectionAnchor);
    _scheduleSelectionAnchor();
    _viewerIdentity = Object();
    _totalPages = 0;
    _initialLocationApplied = false;
    _lastSelection = null;
    // pdfrx caches document references by sourceName, not by their byte data.
    // Keep this reference stable on rebuild and unique to this viewer/book.
    _documentRef = PdfDocumentRefData(
      widget.data,
      sourceName: 'lira-pdf-${identityHashCode(_viewerIdentity)}',
    );
  }

  void _readHighlights() {
    final byPage = <int, List<_PageHighlight>>{};
    for (final raw in widget.highlights) {
      final locationValue = raw['location'];
      final colorValue = raw['color'];
      if (locationValue is! String || colorValue is! String) continue;
      final location = PdfReaderLocation.tryParse(locationValue);
      final hex = colorValue.replaceFirst('#', '');
      if (location == null ||
          !location.isSelection ||
          (hex.length != 6 && hex.length != 8)) {
        continue;
      }
      final colorNumber = int.tryParse(hex, radix: 16);
      if (colorNumber == null) continue;
      final color = Color(
        hex.length == 6 ? 0xFF000000 | colorNumber : colorNumber,
      ).withAlpha(90);
      final id = raw['highlightId'];
      final editableId =
          raw['editable'] == true && id is String && id.isNotEmpty ? id : null;
      for (final selection in location.selections) {
        (byPage[selection.pageNumber] ??= []).add(
          _PageHighlight(selection.rects, color, editableId),
        );
      }
    }
    _highlightsByPage = byPage;
  }

  void _onSelectionGeometryChanged() {
    _selectionGeometryDirty = true;
    _scheduleSelectionAnchor();
  }

  void _scheduleSelectionAnchor() {
    if (!mounted || _anchorScheduled) return;
    _anchorScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _anchorScheduled = false;
      if (!mounted) return;
      // pdfrx delays text notifications by 300 ms. Publish the current native
      // ranges before their anchor so a newly created selection is usable now.
      if (_selectionGeometryDirty && _controller.isReady) {
        _selectionGeometryDirty = false;
        _onTextSelectionChanged(_selectionDelegate.selectedRanges);
      }
      final anchor = _controller.isReady
          ? _selectionDelegate.visibleActiveEdge(
              Offset.zero & MediaQuery.sizeOf(context),
            )
          : null;
      if (_anchorReported && anchor == _lastAnchor) return;
      _anchorReported = true;
      _lastAnchor = anchor;
      widget.onSelectionAnchorChanged?.call(anchor);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _onTextSelectionChanged(List<PdfTextRanges> selections) {
    final selection = PdfReaderSelection.fromTextSelections(selections);
    if (selection == null) {
      if (_lastSelection == null) return;
      _lastSelection = null;
      final page = (_controller.isReady ? _controller.pageNumber : null) ?? 1;
      widget.onTextSelected?.call(
        '',
        (_totalPages > 0 ? page.clamp(1, _totalPages) : 1).toString(),
      );
      return;
    }
    final encoded = selection.location.encode();
    if (_lastSelection == encoded) return;
    _lastSelection = encoded;
    _pendingTap?.cancel();
    _pendingTap = null;
    _tapGeneration++;
    widget.onTextSelected?.call(selection.text, encoded);
  }

  void _cancelObservedTap() {
    _tapGeneration++;
    _pendingTap?.cancel();
    _pendingTap = null;
    _tapStart = null;
    _previousTapUpTime = null;
    _previousTapPosition = null;
    _multiTap = false;
  }

  void _observePointerDown(PointerDownEvent event) {
    if (_pressedPointers.isEmpty) _selectionDelegate.resetEdges();
    _tapGeneration++;
    _pressedPointers.add(event.pointer);
    _pendingTap?.cancel();
    _pendingTap = null;
    if (_pressedPointers.length != 1 || event.buttons != kPrimaryButton) {
      _tapStart = null;
      _previousTapUpTime = null;
      return;
    }
    final previousTime = _previousTapUpTime;
    final previousPosition = _previousTapPosition;
    _multiTap =
        previousTime != null &&
        previousPosition != null &&
        event.timeStamp - previousTime <= kDoubleTapTimeout &&
        (event.localPosition - previousPosition).distance <= kDoubleTapSlop;
    _tapStart = event;
  }

  void _observePointerMove(PointerMoveEvent event) {
    final start = _tapStart;
    if (start != null &&
        start.pointer == event.pointer &&
        (event.localPosition - start.localPosition).distance >
            computeHitSlop(event.kind, null)) {
      _tapGeneration++;
      _tapStart = null;
      _previousTapUpTime = null;
    }
  }

  void _observePointerUp(
    PointerUpEvent event,
    PdfViewerHandleLinkTap handleLinkTap,
  ) {
    _pressedPointers.remove(event.pointer);
    final start = _tapStart;
    _tapStart = null;
    if (start == null ||
        start.pointer != event.pointer ||
        _pressedPointers.isNotEmpty ||
        event.timeStamp - start.timeStamp >= kLongPressTimeout) {
      _previousTapUpTime = null;
      return;
    }
    _previousTapUpTime = event.timeStamp;
    _previousTapPosition = event.localPosition;
    if (_multiTap) return;
    // Observe pointer taps without entering SelectionArea's gesture arena.
    // handleLinkTap also clears selection on non-links, so it must not run
    // before we know this is not native double/triple-click selection.
    final generation = _tapGeneration;
    final identity = _viewerIdentity;
    _pendingTap = Timer(kDoubleTapTimeout, () {
      _pendingTap = null;
      unawaited(
        _handleSingleTap(
          event.localPosition,
          handleLinkTap,
          generation,
          identity,
        ),
      );
    });
  }

  bool _isCurrentTap(
    int generation,
    Object identity,
    PdfViewerController controller,
  ) =>
      mounted &&
      generation == _tapGeneration &&
      identical(identity, _viewerIdentity) &&
      identical(controller, _controller) &&
      controller.isReady;

  Future<void> _handleSingleTap(
    Offset position,
    PdfViewerHandleLinkTap clearSelection,
    int generation,
    Object identity,
  ) async {
    final controller = _controller;
    if (!_isCurrentTap(generation, identity, controller)) return;
    final hit = controller.getPdfPageHitTestResult(
      position,
      useDocumentLayoutCoordinates: false,
    );
    PdfLink? tappedLink;
    if (hit != null) {
      final links = await controller.useDocument(
        (document) => document.pages[hit.page.pageNumber - 1].loadLinks(),
      );
      if (!_isCurrentTap(generation, identity, controller)) return;
      for (final link in links ?? const <PdfLink>[]) {
        if (link.rects.any((rect) => rect.containsPoint(hit.offset))) {
          tappedLink = link;
          break;
        }
      }
    }
    if (!_isCurrentTap(generation, identity, controller)) return;
    // Leave pdfrx's full-view link GestureDetector disabled. Its raw callback
    // still provides native deselection for this confirmed single tap.
    clearSelection(position);
    _selectionDelegate.resetEdges();
    if (tappedLink == null) {
      if (hit != null && _openHighlightAt(hit)) return;
      widget.onCenterTapped?.call();
      return;
    }
    final destination = tappedLink.dest;
    if (destination != null) {
      if (destination.pageNumber >= 1 &&
          destination.pageNumber <= controller.pageCount) {
        await controller.goToDest(destination);
      }
      return;
    }
    final url = tappedLink.url;
    if (url != null &&
        (url.scheme == 'http' || url.scheme == 'https') &&
        url.host.isNotEmpty) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }

  bool _openHighlightAt(PdfPageHitTestResult hit) {
    final onTapped = widget.onHighlightTapped;
    final highlights = _highlightsByPage[hit.page.pageNumber];
    if (onTapped == null || highlights == null) return false;
    // Later entries paint last; hit-test editable highlights in that order.
    for (var index = highlights.length - 1; index >= 0; index--) {
      final highlight = highlights[index];
      final id = highlight.editableId;
      if (id == null) continue;
      for (
        var rectIndex = highlight.rects.length - 1;
        rectIndex >= 0;
        rectIndex--
      ) {
        final rect = highlight.rects[rectIndex];
        if (!rect.containsPoint(hit.offset)) continue;
        final documentRect = _controller.calcRectForRectInsidePage(
          pageNumber: hit.page.pageNumber,
          rect: rect,
        );
        final topLeft = _controller.documentToGlobal(documentRect.topLeft);
        final bottomRight = _controller.documentToGlobal(
          documentRect.bottomRight,
        );
        final renderBox = _controller.renderBox;
        if (topLeft == null || bottomRight == null || renderBox == null) {
          return false;
        }
        final viewport = MatrixUtils.transformRect(
          renderBox.getTransformTo(null),
          Offset.zero & _controller.viewSize,
        ).intersect(Offset.zero & MediaQuery.sizeOf(context));
        final anchor = Rect.fromPoints(
          topLeft,
          bottomRight,
        ).intersect(viewport);
        if (!anchor.isFinite || anchor.isEmpty) return false;
        onTapped(id, anchor);
        return true;
      }
    }
    return false;
  }

  void _observePointerCancel(PointerCancelEvent event) {
    _pressedPointers.remove(event.pointer);
    _cancelObservedTap();
  }

  void _onTrackpadStart(ScaleStartDetails details) {
    _cancelObservedTap();
    _trackpadDocumentFocalPoint = _controller.isReady
        ? _controller.globalToDocument(details.focalPoint)
        : null;
    if (_trackpadDocumentFocalPoint != null) {
      _trackpadStartZoom = _controller.currentZoom;
    }
  }

  void _onTrackpadUpdate(ScaleUpdateDetails details) {
    final reference = _trackpadDocumentFocalPoint;
    if (reference == null || !_controller.isReady) return;
    final focalPoint = _controller.globalToLocal(details.focalPoint);
    if (focalPoint == null) return;
    final zoom = (_trackpadStartZoom * details.scale).clamp(
      _controller.minScale,
      _controller.params.maxScale,
    );
    _controller.value = _controller.calcMatrixFor(
      reference +
          (_controller.viewSize.center(Offset.zero) - focalPoint) / zoom,
      zoom: zoom,
    );
  }

  void _onMarginPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_controller.isReady) return;
    final point = _controller.globalToLocal(event.position);
    if (point == null || (Offset.zero & _controller.viewSize).contains(point)) {
      return;
    }
    _cancelObservedTap();
    _controller.handlePointerSignalEvent(event);
  }

  @override
  void dispose() {
    _cancelObservedTap();
    _observedController?.removeListener(_scheduleSelectionAnchor);
    _selectionDelegate.removeListener(_onSelectionGeometryChanged);
    _selectionDelegate.dispose();
    super.dispose();
  }

  void _paintHighlights(Canvas canvas, Rect pageRect, PdfPage page) {
    final highlights = _highlightsByPage[page.pageNumber];
    if (highlights == null) return;
    canvas.save();
    canvas.clipRect(pageRect);
    for (final highlight in highlights) {
      for (final rect in highlight.rects) {
        canvas.drawRect(
          rect.toRectInPageRect(page: page, pageRect: pageRect),
          highlight.paint,
        );
      }
    }
    canvas.restore();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleSelectionAnchor();
    // Selectable PDF text can hit-test above pdfrx's own scale recognizer.
    // A trackpad-only recognizer covers that path without competing with
    // mouse/touch text selection. Native pdfrx wins where it is hit directly.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      supportedDevices: const {PointerDeviceKind.trackpad},
      onScaleStart: _onTrackpadStart,
      onScaleUpdate: _onTrackpadUpdate,
      onScaleEnd: (_) => _trackpadDocumentFocalPoint = null,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: _onMarginPointerSignal,
        child: ColoredBox(
          color: widget.backgroundColor,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: _buildPdfViewer(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPdfViewer() {
    return PdfViewer(
      _documentRef,
      // pdfrx itself retains the first controller. A different book/controller
      // must get a new viewer State, unlike progress/settings/highlight updates.
      key: ObjectKey(_viewerIdentity),
      controller: _controller,
      initialPageNumber: widget.initialLocation?.pageNumber ?? 1,
      params: PdfViewerParams(
        calculateInitialPageNumber: (document, controller) =>
            (widget.initialLocation?.pageNumber ?? 1)
                .clamp(1, document.pages.length)
                .toInt(),
        backgroundColor: widget.backgroundColor,
        enableTextSelection: true,
        // Lira owns the selection action bar; retain native selection handles,
        // but do not put Flutter's Copy toolbar on top of the application UI.
        selectableRegionInjector: (context, child) {
          _scheduleSelectionAnchor();
          return SelectionArea(
            contextMenuBuilder: (context, state) => const SizedBox.shrink(),
            child: SelectionContainer(
              delegate: _selectionDelegate,
              child: child,
            ),
          );
        },
        onTextSelectionChange: _onTextSelectionChanged,
        pagePaintCallbacks: [_paintHighlights],
        viewerOverlayBuilder: (context, size, handleLinkTap) => [
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _observePointerDown,
            onPointerMove: _observePointerMove,
            onPointerUp: (event) => _observePointerUp(event, handleLinkTap),
            onPointerCancel: _observePointerCancel,
            onPointerSignal: (_) => _cancelObservedTap(),
            onPointerPanZoomStart: (_) => _cancelObservedTap(),
            child: IgnorePointer(child: SizedBox.fromSize(size: size)),
          ),
        ],
        onViewerReady: (document, controller) {
          _totalPages = document.pages.length;
          _scheduleSelectionAnchor();
          final location = widget.initialLocation;
          if (!_initialLocationApplied &&
              location != null &&
              location.isSelection &&
              location.pageNumber <= _totalPages) {
            unawaited(
              controller.goTo(
                controller.calcMatrixForRect(
                  controller.calcRectForRectInsidePage(
                    pageNumber: location.pageNumber,
                    rect: location.targetRect!,
                  ),
                  zoomMax: controller.currentZoom,
                  margin: 24,
                ),
              ),
            );
          }
          _initialLocationApplied = true;
          widget.onDocumentLoaded?.call(document);
          if (_totalPages > 0) {
            widget.onPageChanged?.call(controller.pageNumber ?? 1, _totalPages);
          }
        },
        onPageChanged: (pageNumber) {
          if (pageNumber != null && _totalPages > 0) {
            widget.onPageChanged?.call(pageNumber, _totalPages);
          }
        },
      ),
    );
  }

  // PdfViewer detaches its controller and releases the auto-disposed document
  // reference on unmount. PdfViewerController has no dispose API in pdfrx.
}

/// pdfrx 1.3.5 rejects a zero-area edge rectangle before collecting its text.
/// A non-collapsed horizontal/vertical drag therefore needs subpixel thickness.
/// Keep native gestures, text ranges, fragment rectangles and callbacks intact;
/// only adapt the degenerate edge geometry sent to the native selectable.
class _PdfTextSelectionDelegate extends StaticSelectionContainerDelegate {
  _PdfTextSelectionDelegate({required this.onSelectionEvent});

  final VoidCallback onSelectionEvent;
  final _geometrySizes =
      <Selectable, ({SelectionGeometry geometry, Size size})>{};
  bool _activeStart = false;
  Offset? _start;
  Offset? _end;

  void resetEdges() {
    _start = null;
    _end = null;
  }

  List<PdfTextRanges> get selectedRanges => [
    for (final selectable in selectables)
      if (selectable is PdfPageTextSelectable &&
          selectable.selectedRanges.isNotEmpty)
        selectable.selectedRanges,
  ];

  Rect? visibleActiveEdge(Rect screen) {
    if (value.status != SelectionStatus.uncollapsed) return null;
    final index = _activeStart
        ? currentSelectionStartIndex
        : currentSelectionEndIndex;
    if (index < 0 || index >= selectables.length) return null;
    final selectable = selectables[index];
    final geometry = selectable.value;
    if (geometry.status != SelectionStatus.uncollapsed) return null;
    final point = _activeStart
        ? geometry.startSelectionPoint
        : geometry.endSelectionPoint;
    final captured = _geometrySizes[selectable];
    if (point == null || captured == null || captured.size.width <= 0) {
      return null;
    }
    // pdfrx paints retained selection geometry at the ratio between the page's
    // current width and its width at selection time (including native handles).
    final scale = selectable.size.width / captured.size.width;
    final position = point.localPosition * scale;
    final height = point.lineHeight * scale;
    if (!position.isFinite || !height.isFinite || height <= 0) return null;
    final edge = MatrixUtils.transformRect(
      selectable.getTransformTo(null),
      Rect.fromLTWH(position.dx - 0.5, position.dy - height, 1, height),
    );
    final viewport = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & containerSize,
    ).intersect(screen);
    final visible = edge.intersect(viewport);
    return visible.isFinite && !visible.isEmpty ? visible : null;
  }

  @override
  SelectionResult dispatchSelectionEventToChild(
    Selectable selectable,
    SelectionEvent event,
  ) {
    final result = super.dispatchSelectionEventToChild(selectable, event);
    final geometry = selectable.value;
    if (!identical(_geometrySizes[selectable]?.geometry, geometry)) {
      _geometrySizes[selectable] = (geometry: geometry, size: selectable.size);
    }
    return result;
  }

  @override
  void remove(Selectable selectable) {
    _geometrySizes.remove(selectable);
    super.remove(selectable);
    onSelectionEvent();
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (event is! SelectionEdgeUpdateEvent) {
      resetEdges();
      if (event is GranularlyExtendSelectionEvent) {
        _activeStart = !event.isEnd;
      } else if (event is DirectionallyExtendSelectionEvent) {
        _activeStart = !event.isEnd;
      } else {
        // A long press selects a native fragment first; subsequent movement
        // extends its end edge, including reverse drags.
        _activeStart = false;
      }
      final result = super.dispatchSelectionEvent(event);
      onSelectionEvent();
      return result;
    }
    final isStart = event.type == SelectionEventType.startEdgeUpdate;
    _activeStart = isStart;
    final position = event.globalPosition;
    if (isStart) {
      _start = position;
    } else {
      _end = position;
    }
    final start = _start;
    final end = _end;
    if (start != null && end != null && start != end) {
      final thickness = isStart ? -0.001 : 0.001;
      final dx = start.dx == end.dx ? thickness : 0.0;
      final dy = start.dy == end.dy ? thickness : 0.0;
      if (dx != 0 || dy != 0) {
        final adjusted = position.translate(dx, dy);
        event = isStart
            ? SelectionEdgeUpdateEvent.forStart(
                globalPosition: adjusted,
                granularity: event.granularity,
              )
            : SelectionEdgeUpdateEvent.forEnd(
                globalPosition: adjusted,
                granularity: event.granularity,
              );
      }
    }
    final result = super.dispatchSelectionEvent(event);
    onSelectionEvent();
    return result;
  }
}

class _PageHighlight {
  _PageHighlight(this.rects, Color color, this.editableId)
    : paint = (Paint()..color = color);

  final List<PdfRect> rects;
  final Paint paint;
  final String? editableId;
}
