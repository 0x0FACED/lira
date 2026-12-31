import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:epub_engine/epub_engine.dart';
import 'package:flutter/material.dart' show TextStyle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'reads metadata, nested sections, local images and note links',
    () async {
      final book = await Fb2Parser.parse(_utf8(_book()), zipped: false);
      expect(book.title, 'Книга & мир');
      expect(book.author, 'Лев Николаевич Толстой, Другой Автор');
      expect(book.language, 'ru');
      expect(book.identifiers, ['978-5-00000-000-0']);
      expect(book.chapters, hasLength(2));
      expect(book.images.keys, ['fb2/images/image-1.png']);
      expect(book.coverImage, _png);
      expect(book.images.values.single, _png);
      expect(book.toc.map((entry) => entry.title), ['Начало', 'Примечание']);
      expect(
        book.toc.first.fileName,
        'fb2/body-1-section-1.xhtml#fb2-section-1-1',
      );
      expect(book.toc.first.subItems.single.title, 'Внутри');
      expect(
        book.toc.first.subItems.single.fileName,
        'fb2/body-1-section-1.xhtml#fb2-section-1-1-1',
      );

      final chapter = book.chapters.first;
      final parser = XhtmlParser(
        html: chapter.htmlContent,
        images: book.images,
        documentPath: chapter.fileName,
        baseStyle: const TextStyle(fontSize: 16),
      );
      final elements = parser.parse();
      final text = contentLeaves(elements)
          .whereType<TextBlock>()
          .map((block) => block.span.toPlainText())
          .join('\n');
      expect(text, contains('Текст жирный и курсив, зачёркнутый.'));
      expect(text, contains('Строка стихотворения'));
      expect(text, contains('Ячейка'));
      expect(elements.whereType<ImageBlock>(), hasLength(1));
      expect(parser.anchors, contains('fb2-section-1-1-1'));
      expect(
        parser.links.single.href,
        startsWith('body-2-section-1.xhtml#fb2-section-2-1'),
      );
      expect(chapter.htmlContent, contains('<strong>жирный</strong>'));
      expect(chapter.htmlContent, contains('<em>курсив</em>'));
      expect(chapter.htmlContent, contains('<s>зачёркнутый</s>'));
      expect(chapter.htmlContent, contains('<sub>2</sub>'));
      expect(chapter.htmlContent, contains('<sup>2</sup>'));
      expect(chapter.htmlContent, contains('white-space:pre-wrap'));
      expect(chapter.htmlContent, contains('<blockquote>'));
      expect(chapter.htmlContent, contains('<p><br/></p>'));
    },
  );

  test(
    'keeps stable locators and character ranges when reopened from ZIP',
    () async {
      final raw = _utf8(_book());
      final first = await Fb2Parser.parse(raw, zipped: false);
      final second = await Fb2Parser.parse(
        _zip({'folder/книга.FB2': raw}),
        zipped: true,
      );
      for (var i = 0; i < first.chapters.length; i++) {
        final a = first.chapters[i];
        final b = second.chapters[i];
        expect(b.fileName, a.fileName);
        expect(b.htmlContent, a.htmlContent);
        final parsed = [a, b]
            .map(
              (chapter) => XhtmlParser(
                html: chapter.htmlContent,
                images: first.images,
                documentPath: chapter.fileName,
                baseStyle: const TextStyle(fontSize: 16),
              ).parse(),
            )
            .toList();
        final offsets = parsed
            .map(
              (elements) => contentLeaves(elements)
                  .whereType<TextBlock>()
                  .map(
                    (block) =>
                        '${block.charStart}:${block.charEnd}:${block.span.toPlainText()}',
                  )
                  .toList(),
            )
            .toList();
        expect(offsets[1], offsets[0]);
      }
    },
  );

  for (final endian in [Endian.little, Endian.big]) {
    for (final bom in [false, true]) {
      test('decodes UTF-16 $endian with BOM=$bom', () async {
        final source = '<?xml version="1.0" encoding="UTF-16"?>${_book()}';
        final bytes = _utf16(source, endian, bom: bom);
        final book = await Fb2Parser.parse(bytes, zipped: false);
        expect(book.title, 'Книга & мир');
        expect(book.chapters.first.htmlContent, contains('Текст'));
      });
    }
  }

  test('decodes UTF-8 BOM and declaration', () async {
    final book = await Fb2Parser.parse(
      Uint8List.fromList([
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode('<?xml version="1.0" encoding="UTF-8"?>${_book()}'),
      ]),
      zipped: false,
    );
    expect(book.title, 'Книга & мир');
  });

  test(
    'decodes actual Windows-1251 Cyrillic, punctuation and extended letters',
    () async {
      const source =
          '<?xml version="1.0" encoding="windows-1251"?>'
          '<FictionBook><description><title-info>'
          '<book-title>Ёж, Ґанок, Їжак — мир</book-title>'
          '</title-info></description><body><section>'
          '<p>Съешь ещё этих мягких французских булок.</p>'
          '</section></body></FictionBook>';
      final bytes = Uint8List.fromList(
        source.runes.map((rune) {
          if (rune < 128) return rune;
          if (rune >= 0x410 && rune <= 0x44f) return rune - 0x410 + 0xc0;
          return {
            0x401: 0xa8,
            0x451: 0xb8,
            0x490: 0xa5,
            0x407: 0xaf,
            0x2014: 0x97,
          }[rune]!;
        }).toList(),
      );
      final book = await Fb2Parser.parse(
        _zip({'book.fb2': bytes}),
        zipped: true,
      );
      expect(book.title, 'Ёж, Ґанок, Їжак — мир');
      expect(
        book.chapters.single.htmlContent,
        contains('Съешь ещё этих мягких французских булок.'),
      );
    },
  );

  test('file workers retain resources and close both source formats', () async {
    final directory = await Directory.systemTemp.createTemp('fb2-parser-');
    try {
      for (final zipped in [false, true]) {
        final file = File(
          '${directory.path}/Книга.${zipped ? 'fb2.zip' : 'fb2'}',
        );
        final raw = _utf8(_book());
        await file.writeAsBytes(zipped ? _zip({'книга.fb2': raw}) : raw);
        final book = await Fb2Parser.parseFile(file.path, zipped: zipped);
        await file.delete();
        expect(book.coverImage, _png);
        expect(book.chapters.first.htmlContent, contains('Текст'));
      }
      expect(await directory.list().toList(), isEmpty);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test(
    'keeps body preambles and untitled nested sections in reading order',
    () async {
      final book = await Fb2Parser.parse(
        _utf8(
          '<FictionBook><body id="body">'
          '<title><p>Заглавие</p></title><epigraph><p>До</p></epigraph>'
          '<section><p>Раз</p><section><p>Два</p></section></section>'
          '<p>После</p></body></FictionBook>',
        ),
        zipped: false,
      );
      expect(book.chapters, hasLength(3));
      expect(book.chapters[0].htmlContent, contains('До'));
      expect(book.chapters[1].htmlContent, contains('Раз'));
      expect(book.chapters[1].htmlContent, contains('Два'));
      expect(book.chapters[2].htmlContent, contains('После'));
      expect(
        book.toc.single.subItems.single.fileName,
        endsWith('#fb2-section-1-1-1'),
      );
    },
  );

  test(
    'rewrites XHTML and SVG without active or external resource attributes',
    () async {
      final svg = base64.encode(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" '
          'onload="alert(1)"><script>evil()</script>'
          '<image href="https://example.com/pixel"/>'
          '<rect width="10" height="10" fill="url(https://example.com/fill)"/>'
          '<style>@import "https://example.com/font";</style>'
          '<path d="M0 0 L10 10"/></svg>',
        ),
      );
      final source =
          '<FictionBook><body><section id="safe">'
          '<p onclick="evil()" style="background:url(https://example.com)">'
          '&lt;script&gt; &amp; &quot;quoted&quot;'
          '<a href="javascript:evil()">bad</a>'
          '<a href="https://example.com">external</a></p>'
          '<script>evil()</script><iframe src="https://example.com"/>'
          '<image href="https://example.com/external.png"/>'
          '<image href="#svg"/></section></body>'
          '<binary id="svg" content-type="image/svg+xml">$svg</binary>'
          '</FictionBook>';
      final book = await Fb2Parser.parse(_utf8(source), zipped: false);
      final html = book.chapters.single.htmlContent;
      expect(html, contains('&lt;script&gt; &amp; &quot;quoted&quot;'));
      for (final forbidden in [
        'https:',
        'javascript:',
        'onclick',
        'evil()',
        '<script',
        '<iframe',
      ]) {
        expect(html, isNot(contains(forbidden)));
      }
      final safeSvg = utf8.decode(book.images.values.single);
      expect(safeSvg, contains('<path d="M0 0 L10 10">'));
      for (final forbidden in [
        'https:',
        'onload',
        '<script',
        '<image',
        '<style',
        'url(',
      ]) {
        expect(safeSvg, isNot(contains(forbidden)));
      }
    },
  );

  test(
    'rejects invalid XML, DTDs, duplicate IDs and unsupported encodings',
    () async {
      for (final source in [
        '<html><body>not FB2</body></html>',
        '<FictionBook><body><section>',
        '<!DOCTYPE FictionBook [<!ENTITY x "boom">]><FictionBook><body>&x;</body></FictionBook>',
        '<FictionBook><body><section id="same"/><section id="same"/></body></FictionBook>',
        '<?xml version="1.0" encoding="koi8-r"?><FictionBook><body/></FictionBook>',
        '<FictionBook><description/></FictionBook>',
        '<FictionBook><body><section><p> </p></section></body></FictionBook>',
        '<FictionBook><body><section>${List.filled(130, '<p>').join()}x'
            '${List.filled(130, '</p>').join()}</section></body></FictionBook>',
      ]) {
        await expectLater(
          Fb2Parser.parse(_utf8(source), zipped: false),
          throwsA(isA<FormatException>()),
        );
      }
      await expectLater(
        Fb2Parser.parse(Uint8List.fromList([0xff, 0xfe, 0x41]), zipped: false),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        Fb2Parser.parse(
          _utf8(
            '<FictionBook><body><section><p>Text</p></section></body>'
            '<binary content-type="image/png">${base64.encode(_png)}</binary>'
            '</FictionBook>',
          ),
          zipped: false,
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'keeps the first image when an FB2 repeats a binary ID',
    () async {
      final secondPng = Uint8List.fromList([..._png, 0]);
      final source = _book().replaceFirst(
        '</FictionBook>',
        '<binary id="cover" content-type="image/png">${base64.encode(secondPng)}</binary>'
            '</FictionBook>',
      );
      final book = await Fb2Parser.parse(_utf8(source), zipped: false);
      expect(book.images.keys, ['fb2/images/image-1.png']);
      expect(book.coverImage, _png);
    },
  );

  test(
    'rejects ambiguous ZIPs, missing payloads, traversal and truncated ZIPs',
    () async {
      final raw = _utf8(_book());
      final valid = _zip({'book.fb2': raw});
      for (final bytes in [
        _zip({'a.fb2': raw, 'b.FB2': raw}),
        _zip({'a.txt': raw}),
        _zip({'../book.fb2': raw}),
        _zip({'book.fb2': raw, 'BOOK.FB2': raw}),
        Uint8List.sublistView(valid, 0, valid.length - 7),
        _utf8('<FictionBook/>'),
      ]) {
        await expectLater(
          Fb2Parser.parse(bytes, zipped: true),
          throwsA(isA<FormatException>()),
        );
      }
    },
  );

  test(
    'checks CRCs including ancillary files and bounds actual inflation',
    () async {
      for (final ancillary in [false, true]) {
        final bytes = _zip({
          'book.fb2': _utf8(_book()),
          if (ancillary) 'readme.txt': _utf8('readme'),
        });
        final directory = ZipDirectory.read(InputStream(bytes));
        final header = ancillary
            ? directory.fileHeaders.last
            : directory.fileHeaders.first;
        final central = _centralOffset(bytes, ancillary ? 1 : 0);
        final data = ByteData.sublistView(bytes);
        data.setUint32(central + 16, 0x12345678, Endian.little);
        data.setUint32(
          header.localHeaderOffset! + 14,
          0x12345678,
          Endian.little,
        );
        await expectLater(
          Fb2Parser.parse(bytes, zipped: true),
          throwsA(isA<FormatException>()),
        );
      }
      final bytes = _zip({'book.fb2': _utf8(_book())});
      final data = ByteData.sublistView(bytes);
      final central = _centralOffset(bytes, 0);
      data.setUint32(central + 24, 1, Endian.little);
      data.setUint32(22, 1, Endian.little);
      await expectLater(
        Fb2Parser.parse(bytes, zipped: true),
        throwsA(isA<FormatException>()),
      );
      data.setUint32(central + 24, 64 * 1024 * 1024 + 1, Endian.little);
      data.setUint32(22, 64 * 1024 * 1024 + 1, Endian.little);
      await expectLater(
        Fb2Parser.parse(bytes, zipped: true),
        throwsA(isA<FormatException>()),
      );
    },
  );
}

Uint8List _utf8(String source) => utf8.encode(source);

Uint8List _utf16(String source, Endian endian, {required bool bom}) {
  final bytes = Uint8List(source.length * 2 + (bom ? 2 : 0));
  final data = ByteData.sublistView(bytes);
  if (bom) data.setUint16(0, 0xfeff, endian);
  for (var i = 0; i < source.length; i++) {
    data.setUint16(i * 2 + (bom ? 2 : 0), source.codeUnitAt(i), endian);
  }
  return bytes;
}

Uint8List _zip(Map<String, Uint8List> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

int _centralOffset(Uint8List bytes, int entry) {
  final directory = ZipDirectory.read(InputStream(bytes));
  var offset = directory.centralDirectoryOffset;
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i < entry; i++) {
    offset +=
        46 +
        data.getUint16(offset + 28, Endian.little) +
        data.getUint16(offset + 30, Endian.little) +
        data.getUint16(offset + 32, Endian.little);
  }
  return offset;
}

final _png = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl6V9sAAAAASUVORK5CYII=',
);

String _book() =>
    '''
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"
 xmlns:l="http://www.w3.org/1999/xlink">
 <description><title-info><book-title>Книга &amp; мир</book-title>
  <author><first-name>Лев</first-name><middle-name>Николаевич</middle-name><last-name>Толстой</last-name></author>
  <author><nickname>Другой Автор</nickname></author><lang>ru</lang>
  <coverpage><image l:href="#cover"/></coverpage></title-info>
  <publish-info><isbn>978-5-00000-000-0</isbn></publish-info></description>
 <body><section id="start"><title><p>Начало</p></title>
  <p>Текст <strong>жирный</strong> и <emphasis>курсив</emphasis>, <strikethrough>зачёркнутый</strikethrough>.</p>
  <p>H<sub>2</sub>O и x<sup>2</sup> <a l:href="#note" type="note">[1]</a></p>
  <empty-line/><cite><p>Цитата</p></cite>
  <poem><stanza><v>Строка стихотворения</v><v>Ещё строка</v></stanza></poem>
  <table><tr><td>Ячейка</td></tr></table><image l:href="#cover"/>
  <section id="nested"><title><p>Внутри</p></title><p>Вложенный текст</p></section>
 </section></body>
 <body name="notes"><section id="note"><title><p>Примечание</p></title><p>Сноска</p></section></body>
 <binary id="cover" content-type="image/png">${base64.encode(_png)}</binary>
</FictionBook>
''';
