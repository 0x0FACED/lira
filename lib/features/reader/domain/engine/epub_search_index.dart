part of 'epub_book_reader_engine.dart';

typedef _EpubIndexInput = ({
  List<EpubChapter> chapters,
  List<TOCItem> toc,
  Map<String, Uint8List> images,
  Map<String, String> stylesheets,
});
typedef _EpubSearchIndex = List<_EpubSearchChapter>;

/// One index for the loaded book, independent of any particular query.
class _EpubIndexJob {
  final _completion = Completer<_EpubSearchIndex?>();
  RawReceivePort? _port;
  Isolate? _isolate;

  Future<_EpubSearchIndex?> get result => _completion.future;

  void start(ParsedEpub epub) {
    final input = (
      chapters: epub.chapters,
      toc: epub.toc,
      images: XhtmlParser.textIndexImages(epub.images),
      stylesheets: epub.stylesheets,
    );
    if (kIsWeb) {
      unawaited(_buildWeb(input));
    } else {
      final port = RawReceivePort(_receive);
      _port = port;
      unawaited(_spawn(input, port.sendPort));
    }
  }

  Future<void> _spawn(_EpubIndexInput input, SendPort reply) async {
    try {
      final isolate = await Isolate.spawn(
        _indexOnWorker,
        (input, reply),
        onError: reply,
        onExit: reply,
        debugName: 'EPUB search index',
      );
      if (_completion.isCompleted) {
        isolate.kill(priority: Isolate.immediate);
      } else {
        _isolate = isolate;
      }
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  Future<void> _buildWeb(_EpubIndexInput input) async {
    try {
      final chapters = <_EpubSearchChapter>[];
      final iterator = _indexChapters(input).iterator;
      while (true) {
        // Web has no Dart worker isolates. Keep yielding between chapters.
        await Future<void>.delayed(Duration.zero);
        if (_completion.isCompleted) return;
        if (!iterator.moveNext()) break;
        chapters.add(iterator.current);
      }
      _completion.complete(chapters);
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _receive(Object? message) {
    switch (message) {
      case _EpubSearchIndex index:
        _closePort();
        _completion.complete(index);
      case (FormatException error, String stack):
        _fail(error, StackTrace.fromString(stack));
      case [String error, String stack]:
        final remote = RemoteError(error, stack);
        _fail(remote, remote.stackTrace);
      default:
        _fail(StateError('EPUB search index worker exited without a result'));
    }
  }

  void _fail(Object error, [StackTrace? stack]) {
    if (_completion.isCompleted) return;
    _closePort();
    _completion.completeError(error, stack);
  }

  void cancel() {
    if (_completion.isCompleted) return;
    _isolate?.kill(priority: Isolate.immediate);
    _closePort();
    _completion.complete(null);
  }

  void _closePort() {
    _port?.close();
    _port = null;
    _isolate = null;
  }
}

void _indexOnWorker((_EpubIndexInput, SendPort) message) {
  final (input, reply) = message;
  try {
    // Transfer ownership of the finished index, not a copy of the chapter trees.
    Isolate.exit(reply, _indexChapters(input).toList(growable: false));
  } on FormatException catch (error, stack) {
    Isolate.exit(reply, (error, stack.toString()));
  }
}

Iterable<_EpubSearchChapter> _indexChapters(_EpubIndexInput input) sync* {
  final toc = _indexSearchToc(input.toc);
  for (final chapter in input.chapters) {
    final parser = XhtmlParser(
      html: chapter.htmlContent,
      images: input.images,
      documentPath: chapter.fileName,
      stylesheets: input.stylesheets,
      baseStyle: const TextStyle(fontSize: 16),
    );
    final elements = parser.parse();
    final text = StringBuffer();
    final runs = <_EpubSearchRun>[];
    var hasText = false;
    for (final leaf in contentLeaves(elements)) {
      if (leaf is! TextBlock) continue;
      final value = leaf.span.toPlainText(includeSemanticsLabels: false);
      if (value.isEmpty) continue;
      // Blocks have no separator in native coordinates. Keep the searchable
      // boundary in a separate text space, then map the result back to its run.
      if (runs.isNotEmpty) text.write('\n');
      runs.add(
        _EpubSearchRun(text.length, text.length + value.length, leaf.charStart),
      );
      text.write(value);
      hasText = hasText || value.trim().isNotEmpty;
    }

    final titles = <int, String>{};
    if (chapter.title.trim().isNotEmpty) titles[0] = chapter.title;
    for (final item in toc[chapter.fileName] ?? const []) {
      final offset = item.anchor == null ? 0 : parser.anchors[item.anchor];
      if (offset != null) titles[offset] = item.title;
    }
    final sections = titles.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    yield _EpubSearchChapter(
      text: text.toString(),
      runs: runs,
      hasText: hasText,
      sections: sections,
      anchors: parser.anchors,
    );
  }
}

Map<String, List<({String title, String? anchor})>> _indexSearchToc(
  List<TOCItem> items,
) {
  final result = <String, List<({String title, String? anchor})>>{};
  void visit(List<TOCItem> items) {
    for (final item in items) {
      final uri = Uri.tryParse(item.fileName);
      if (uri != null &&
          !uri.hasScheme &&
          !uri.hasAuthority &&
          item.title.trim().isNotEmpty) {
        (result[uri.pathSegments.join('/')] ??= []).add((
          title: item.title,
          anchor: uri.hasFragment ? Uri.decodeComponent(uri.fragment) : null,
        ));
      }
      visit(item.subItems);
    }
  }

  visit(items);
  return result;
}

class _EpubSearchRun {
  const _EpubSearchRun(this.textStart, this.textEnd, this.chapterStart);

  final int textStart;
  final int textEnd;
  final int chapterStart;
}

class _EpubSearchChapter {
  const _EpubSearchChapter({
    required this.text,
    required this.runs,
    required this.hasText,
    required this.sections,
    required this.anchors,
  });

  final String text;
  final List<_EpubSearchRun> runs;
  final bool hasText;
  final List<MapEntry<int, String>> sections;
  final Map<String, int> anchors;

  int chapterOffset(int textOffset) {
    var low = 0;
    var high = runs.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (runs[middle].textEnd <= textOffset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    final run = runs[low];
    return run.chapterStart + textOffset - run.textStart;
  }

  String? titleAt(int offset) {
    var low = 0;
    var high = sections.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (sections[middle].key <= offset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low == 0 ? null : sections[low - 1].value;
  }
}
