import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'epub_parser.dart';
import 'fb2_source.dart';

ParsedEpub parseFb2(InputStreamBase input, {required bool zipped}) {
  final source = decodeFb2Text(readFb2Source(input, zipped: zipped));
  final document = _readXml(source);
  final root = document.rootElement;
  if (root.name.local != 'FictionBook' ||
      (root.namespaceUri != null &&
          root.namespaceUri!.isNotEmpty &&
          root.namespaceUri != 'http://www.gribuser.ru/xml/fictionbook/2.0')) {
    throw const FormatException('Not a FictionBook document');
  }
  return _FictionBook(root).parse();
}

XmlDocument _readXml(String source) {
  // DTDs/entities are unnecessary for FB2 and must never introduce resources or
  // expansion. xml's predefined entities remain available for ordinary prose.
  if (RegExp(
    r'<!\s*(DOCTYPE|ENTITY)\b',
    caseSensitive: false,
  ).hasMatch(source)) {
    throw const FormatException(
      'FB2 document types and entities are unsupported',
    );
  }
  final document = XmlDocument.parse(source);
  final stack = <({XmlElement element, int depth})>[
    (element: document.rootElement, depth: 0),
  ];
  var count = 0;
  while (stack.isNotEmpty) {
    final current = stack.removeLast();
    if (current.depth > 128 || ++count > 1000000) {
      throw const FormatException(
        'FB2 document structure exceeds safety limits',
      );
    }
    for (final element in current.element.childElements) {
      stack.add((element: element, depth: current.depth + 1));
    }
  }
  return document;
}

XmlElement? _child(XmlElement? parent, String name) {
  if (parent == null) return null;
  for (final child in parent.childElements) {
    if (child.name.local == name) return child;
  }
  return null;
}

String _text(XmlElement? element) =>
    element?.innerText.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

String? _attribute(XmlElement element, String name) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == name) return attribute.value;
  }
  return null;
}

String _escape(String value) =>
    const HtmlEscape(HtmlEscapeMode.attribute).convert(value);

class _FictionBook {
  final XmlElement root;
  final _chapters = <_Chapter>[];
  final _locations = <String, String>{};
  final _anchors = <XmlElement, String>{};
  final _imagePaths = <String, String>{};
  final _images = <String, Uint8List>{};
  final _sections = <XmlElement, String>{};
  var _anchorIndex = 0;
  var _hasReadableContent = false;

  _FictionBook(this.root);

  ParsedEpub parse() {
    final description = _child(root, 'description');
    final info = _child(description, 'title-info');
    final title = _text(_child(info, 'book-title'));
    final language = _text(_child(info, 'lang'));
    final authors = <String>[];
    for (final author in info?.childElements ?? <XmlElement>[]) {
      if (author.name.local != 'author') continue;
      var name = ['first-name', 'middle-name', 'last-name']
          .map((part) => _text(_child(author, part)))
          .where((part) => part.isNotEmpty)
          .join(' ');
      if (name.isEmpty) name = _text(_child(author, 'nickname'));
      if (name.isNotEmpty) authors.add(name);
    }
    final identifiers = <String>[];
    final publishInfo = _child(description, 'publish-info');
    for (final element in publishInfo?.childElements ?? <XmlElement>[]) {
      if (element.name.local == 'isbn' && _text(element).isNotEmpty) {
        identifiers.add(_text(element));
      }
    }
    _readImages();
    var bodyIndex = 0;
    for (final body in root.childElements) {
      if (body.name.local != 'body') continue;
      bodyIndex++;
      var sectionIndex = 0;
      var preambleIndex = 0;
      final pending = <XmlNode>[];
      void flush() {
        if (!pending.any(
          (node) =>
              node is XmlElement ||
              (node is XmlText && node.value.trim().isNotEmpty),
        )) {
          pending.clear();
          return;
        }
        preambleIndex++;
        _chapters.add(
          _Chapter(
            'fb2/body-$bodyIndex-preamble-$preambleIndex.xhtml',
            _text(_child(body, 'title')),
            List.of(pending),
          ),
        );
        pending.clear();
      }

      for (final node in body.children) {
        if (node is XmlElement && node.name.local == 'section') {
          flush();
          sectionIndex++;
          _indexSections(node, '$bodyIndex-$sectionIndex');
          _chapters.add(
            _Chapter(
              'fb2/body-$bodyIndex-section-$sectionIndex.xhtml',
              _text(_child(node, 'title')),
              [node],
            ),
          );
        } else {
          pending.add(node);
        }
      }
      flush();
      if (_attribute(body, 'id') case final String id) {
        final bodyChapters = _chapters.where(
          (chapter) => chapter.path.startsWith('fb2/body-$bodyIndex-'),
        );
        if (bodyChapters.isNotEmpty) {
          _addLocation(id, bodyChapters.first.path);
        }
      }
    }
    if (_chapters.isEmpty)
      throw const FormatException('FB2 has no readable body');
    for (final chapter in _chapters) {
      for (final node in chapter.nodes) {
        if (node is XmlElement) _indexAnchors(node, chapter.path);
      }
    }
    final toc = <TOCItem>[];
    for (final chapter in _chapters) {
      for (final node in chapter.nodes) {
        if (node is XmlElement && node.name.local == 'section') {
          toc.add(_toc(node, chapter.path));
        }
      }
    }
    final cover = _child(_child(info, 'coverpage'), 'image');
    final coverId = cover == null ? null : _fragment(_attribute(cover, 'href'));
    final coverPath = coverId == null ? null : _imagePaths[coverId];
    final chapters = <EpubChapter>[];
    for (var i = 0; i < _chapters.length; i++) {
      final chapter = _chapters[i];
      final content = StringBuffer();
      for (final node in chapter.nodes) {
        _write(node, content, depth: 0);
      }
      chapters.add(
        EpubChapter(
          title: chapter.title.isEmpty
              ? (title.isEmpty ? 'Untitled' : title)
              : chapter.title,
          htmlContent:
              '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
              '<title>${_escape(chapter.title)}</title></head><body>'
              '$content</body></html>',
          fileName: chapter.path,
        ),
      );
    }
    if (!_hasReadableContent) {
      throw const FormatException('FB2 has no readable body');
    }
    return ParsedEpub(
      title: title.isEmpty ? 'Unknown Title' : title,
      author: authors.isEmpty ? 'Unknown Author' : authors.join(', '),
      language: language.isEmpty ? null : language,
      identifiers: identifiers,
      coverImage: coverPath == null ? null : _images[coverPath],
      chapters: chapters,
      toc: toc,
      images: _images,
    );
  }

  void _readImages() {
    final ids = <String>{};
    var index = 0;
    for (final binary in root.childElements) {
      if (binary.name.local != 'binary') continue;
      final id = _attribute(binary, 'id');
      if (id == null || id.isEmpty) {
        throw const FormatException('Missing FB2 binary ID');
      }
      if (!ids.add(id)) continue;
      final type = (_attribute(binary, 'content-type') ?? '')
          .toLowerCase()
          .trim();
      final extension = switch (type) {
        'image/png' => 'png',
        'image/jpeg' || 'image/jpg' => 'jpg',
        'image/gif' => 'gif',
        'image/webp' => 'webp',
        'image/bmp' => 'bmp',
        'image/svg+xml' => 'svg',
        _ => null,
      };
      if (extension == null) continue;
      var bytes = base64.decode(
        binary.innerText.replaceAll(RegExp(r'\s+'), ''),
      );
      // SVGs are rewritten rather than trusting their MIME declaration or XML.
      final prefix = utf8
          .decode(bytes.take(256).toList(), allowMalformed: true)
          .trimLeft();
      if (extension == 'svg' || prefix.startsWith('<')) {
        bytes = _sanitizeSvg(decodeFb2Text(bytes));
      }
      final actualExtension = extension == 'svg' || prefix.startsWith('<')
          ? 'svg'
          : extension;
      final path = 'fb2/images/image-${++index}.$actualExtension';
      _imagePaths[id] = path;
      _images[path] = bytes;
    }
  }

  void _indexSections(XmlElement section, String number) {
    _sections[section] = 'fb2-section-$number';
    var childIndex = 0;
    for (final child in section.childElements) {
      if (child.name.local == 'section') {
        _indexSections(child, '$number-${++childIndex}');
      }
    }
  }

  void _indexAnchors(XmlElement element, String chapterPath) {
    final sourceId = _attribute(element, 'id');
    final anchor =
        _sections[element] ??
        (sourceId == null ? null : 'fb2-id-${++_anchorIndex}');
    if (anchor != null) {
      _anchors[element] = anchor;
      if (sourceId != null) _addLocation(sourceId, '$chapterPath#$anchor');
    }
    for (final child in element.childElements) {
      _indexAnchors(child, chapterPath);
    }
  }

  void _addLocation(String id, String path) {
    if (id.isEmpty || _locations.containsKey(id)) {
      throw const FormatException('Missing or duplicate FB2 content ID');
    }
    _locations[id] = path;
  }

  TOCItem _toc(XmlElement section, String chapterPath) {
    final title = _text(_child(section, 'title'));
    return TOCItem(
      title: title.isEmpty ? 'Untitled' : title,
      fileName: '$chapterPath#${_sections[section]}',
      subItems: [
        for (final child in section.childElements)
          if (child.name.local == 'section') _toc(child, chapterPath),
      ],
    );
  }

  void _write(
    XmlNode node,
    StringBuffer out, {
    required int depth,
    bool heading = false,
  }) {
    if (node is XmlText || node is XmlCDATA) {
      final text = node.value!;
      if (!_hasReadableContent && text.trim().isNotEmpty) {
        _hasReadableContent = true;
      }
      out.write(_escape(text));
      return;
    }
    if (node is! XmlElement) return;
    final name = node.name.local;
    // Unknown foreign markup is not a new route to HTML or active content.
    if (node.namespaceUri != null &&
        node.namespaceUri!.isNotEmpty &&
        node.namespaceUri != 'http://www.gribuser.ru/xml/fictionbook/2.0')
      return;
    if (const {
      'script',
      'style',
      'iframe',
      'object',
      'embed',
      'binary',
      'stylesheet',
    }.contains(name))
      return;
    final anchor = _anchors[node];
    final id = anchor == null ? '' : ' id="${_escape(anchor)}"';
    if (name == 'image') {
      final sourceId = _fragment(_attribute(node, 'href'));
      final path = sourceId == null ? null : _imagePaths[sourceId];
      if (path != null) {
        _hasReadableContent = true;
        out.write(
          '<img$id src="${_escape(path.substring(4))}" '
          'alt="${_escape(_attribute(node, 'alt') ?? '')}"/>',
        );
      } else if (anchor != null) {
        out.write('<span$id></span>');
      }
      return;
    }
    if (name == 'empty-line') {
      out.write('<p$id><br/></p>');
      return;
    }
    final level = depth.clamp(1, 6);
    final tag = switch (name) {
      'section' || 'title' || 'poem' || 'stanza' || 'annotation' => 'div',
      'p' => heading ? 'h$level' : 'p',
      'subtitle' => 'h${(depth + 1).clamp(1, 6)}',
      'v' || 'text-author' || 'date' => 'p',
      'strong' => 'strong',
      'emphasis' => 'em',
      'strikethrough' => 's',
      'sub' ||
      'sup' ||
      'code' ||
      'a' ||
      'table' ||
      'tr' ||
      'td' ||
      'th' => name,
      'epigraph' || 'cite' => 'blockquote',
      _ => 'span',
    };
    out.write('<$tag$id');
    if (name == 'a') {
      final sourceId = _fragment(_attribute(node, 'href'));
      final target = sourceId == null ? null : _locations[sourceId];
      if (target != null) {
        // Every chapter sits directly in fb2/, so links are local relative URIs.
        out.write(' href="${_escape(target.substring(4))}"');
      }
    }
    if (name == 'td' || name == 'th') {
      for (final attribute in ['colspan', 'rowspan']) {
        final value = int.tryParse(_attribute(node, attribute) ?? '');
        if (value != null && value >= 1 && value <= 100) {
          out.write(' $attribute="$value"');
        }
      }
    }
    if (name == 'v') out.write(' style="white-space:pre-wrap;margin:0"');
    if (name == 'text-author') out.write(' style="text-align:right"');
    if (name == 'code') out.write(' style="white-space:pre-wrap"');
    out.write('>');
    for (final child in node.children) {
      _write(
        child,
        out,
        depth: name == 'section' ? depth + 1 : depth,
        heading: name == 'title',
      );
    }
    out.write('</$tag>');
  }
}

String? _fragment(String? href) {
  if (href == null || !href.startsWith('#') || href.length < 2) return null;
  try {
    return Uri.decodeComponent(href.substring(1));
  } on FormatException {
    return null;
  }
}

class _Chapter {
  final String path;
  final String title;
  final List<XmlNode> nodes;

  _Chapter(this.path, this.title, this.nodes);
}

Uint8List _sanitizeSvg(String source) {
  final root = _readXml(source).rootElement;
  if (root.name.local != 'svg') throw const FormatException('Invalid FB2 SVG');
  const tags = {
    'svg',
    'g',
    'path',
    'rect',
    'circle',
    'ellipse',
    'line',
    'polyline',
    'polygon',
    'defs',
    'linearGradient',
    'radialGradient',
    'stop',
    'clipPath',
    'mask',
    'text',
    'tspan',
    'title',
    'desc',
    'use',
    'symbol',
  };
  const attributes = {
    'id',
    'x',
    'y',
    'x1',
    'y1',
    'x2',
    'y2',
    'width',
    'height',
    'viewBox',
    'preserveAspectRatio',
    'd',
    'points',
    'cx',
    'cy',
    'r',
    'rx',
    'ry',
    'transform',
    'fill',
    'fill-opacity',
    'fill-rule',
    'stroke',
    'stroke-width',
    'stroke-opacity',
    'stroke-linecap',
    'stroke-linejoin',
    'stroke-dasharray',
    'opacity',
    'offset',
    'stop-color',
    'stop-opacity',
    'gradientUnits',
    'gradientTransform',
    'spreadMethod',
    'fx',
    'fy',
    'clip-path',
    'clip-rule',
    'mask',
    'text-anchor',
    'font-family',
    'font-size',
    'font-weight',
    'font-style',
  };
  final out = StringBuffer();
  void write(XmlNode node) {
    if (node is XmlText || node is XmlCDATA) {
      out.write(_escape(node.value!));
    } else if (node is XmlElement && tags.contains(node.name.local)) {
      final tag = node.name.local;
      out.write('<$tag');
      if (identical(node, root))
        out.write(' xmlns="http://www.w3.org/2000/svg"');
      for (final attribute in node.attributes) {
        final name = attribute.name.local;
        final value = attribute.value;
        if (name == 'href') {
          if (value.startsWith('#')) out.write(' href="${_escape(value)}"');
        } else if (attributes.contains(name) &&
            (!value.toLowerCase().contains('url') ||
                RegExp(r'^url\(#[a-zA-Z0-9_.:-]+\)$').hasMatch(value))) {
          out.write(' $name="${_escape(value)}"');
        }
      }
      out.write('>');
      for (final child in node.children) {
        write(child);
      }
      out.write('</$tag>');
    }
  }

  write(root);
  return utf8.encode(out.toString());
}
