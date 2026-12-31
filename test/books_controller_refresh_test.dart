import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lira/core/database/app_database.dart';
import 'package:lira/core/di/injection.dart';
import 'package:lira/features/books/data/repositories/books_local_repository.dart';
import 'package:lira/features/books/domain/models/book_dto.dart';
import 'package:lira/features/books/domain/providers/books_provider.dart';
import 'package:lira/features/settings/data/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SelectedBook extends FileSelectorPlatform {
  _SelectedBook(this.path);

  final String path;
  List<XTypeGroup>? types;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    types = acceptedTypeGroups;
    return XFile(path);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sharedPrefs = await SharedPreferences.getInstance();
  });

  test('importing an EPUB without a creator stores an empty author', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lira-missing-author-',
    );
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final repository = BooksLocalRepository(database);
    getIt.registerSingleton<BooksLocalRepository>(repository);
    final container = ProviderContainer();
    final selector = FileSelectorPlatform.instance;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() async {
      FileSelectorPlatform.instance = selector;
      messenger.setMockMethodCallHandler(pathChannel, null);
      container.dispose();
      await getIt.reset();
      await database.close();
      await directory.delete(recursive: true);
    });
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return directory.path;
      }
      throw StateError('Unexpected path-provider call: ${call.method}');
    });
    final archive = Archive();
    void addText(String path, String text) {
      final bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    addText('mimetype', 'application/epub+zip');
    addText('META-INF/container.xml', '''
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
<rootfiles><rootfile full-path="EPUB/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''');
    addText('EPUB/content.opf', '''
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">missing-author</dc:identifier><dc:title>Anonymous book</dc:title>
<dc:language>en</dc:language></metadata>
<manifest><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest>
<spine><itemref idref="chapter"/></spine></package>''');
    addText(
      'EPUB/chapter.xhtml',
      '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Anonymous writing.</p></body></html>',
    );
    final file = await File(
      '${directory.path}/anonymous.epub',
    ).writeAsBytes(ZipEncoder().encode(archive)!);
    FileSelectorPlatform.instance = _SelectedBook(file.path);
    await container.read(booksControllerProvider.future);
    await container.read(booksControllerProvider.notifier).importBook();
    final imported = container
        .read(booksControllerProvider)
        .requireValue
        .single;
    expect(imported.title, 'Anonymous book');
    expect(imported.author, isEmpty);
    expect(imported.pageCount, greaterThan(0));
    expect((await repository.getBookById(imported.id))!.author, isEmpty);
    expect(await File(imported.fileUrl!).exists(), isTrue);
  });

  group('local FB2 import', () {
    late Directory directory;
    late AppDatabase database;
    late BooksLocalRepository repository;
    late ProviderContainer container;
    late FileSelectorPlatform previousSelector;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const cover =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl6zAAAAABJRU5ErkJggg==';
    const fictionBook =
        '''<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"
 xmlns:l="http://www.w3.org/1999/xlink">
 <description><title-info>
  <author><first-name>Jane</first-name><last-name>Writer</last-name></author>
  <book-title>Offline stories</book-title><lang>ru</lang>
  <coverpage><image l:href="#cover"/></coverpage>
 </title-info><publish-info><isbn>9780306406157</isbn></publish-info></description>
 <body><section><title><p>Chapter one</p></title><p>A readable offline story.</p></section></body>
 <binary id="cover" content-type="image/png">$cover</binary>
</FictionBook>''';

    List<int> zip(Map<String, String> files) {
      final archive = Archive();
      for (final entry in files.entries) {
        final bytes = utf8.encode(entry.value);
        archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
      }
      return ZipEncoder().encode(archive)!;
    }

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('lira-fb2-import-');
      database = AppDatabase.forTesting(NativeDatabase.memory());
      repository = BooksLocalRepository(database);
      getIt.registerSingleton<BooksLocalRepository>(repository);
      container = ProviderContainer();
      previousSelector = FileSelectorPlatform.instance;
      messenger.setMockMethodCallHandler(pathChannel, (call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return directory.path;
        }
        throw StateError('Unexpected path-provider call: ${call.method}');
      });
      await container.read(booksControllerProvider.future);
    });

    tearDown(() async {
      FileSelectorPlatform.instance = previousSelector;
      messenger.setMockMethodCallHandler(pathChannel, null);
      container.dispose();
      await getIt.reset();
      await database.close();
      await directory.delete(recursive: true);
    });

    for (final suffix in ['fb2', 'FB2.ZIP', 'zip']) {
      test(
        '$suffix keeps original bytes and imports embedded metadata',
        () async {
          final bytes = suffix == 'fb2'
              ? utf8.encode(fictionBook)
              : zip({'nested/story.fb2': fictionBook, 'readme.txt': 'A book'});
          final file = await File(
            '${directory.path}/source.$suffix',
          ).writeAsBytes(bytes);
          final selector = _SelectedBook(file.path);
          FileSelectorPlatform.instance = selector;
          final controller = container.read(booksControllerProvider.notifier);
          await controller.importBook();
          final imported = container
              .read(booksControllerProvider)
              .requireValue
              .single;
          final format = suffix == 'fb2' ? 'fb2' : 'fb2.zip';
          expect(imported.format, format);
          expect(imported.fileUrl, endsWith('.$format'));
          expect(await File(imported.fileUrl!).readAsBytes(), bytes);
          expect(imported.fileSizeBytes, bytes.length);
          expect(imported.title, 'Offline stories');
          expect(imported.author, 'Jane Writer');
          expect(imported.pageCount, greaterThan(0));
          expect(
            await File(imported.coverUrl!).readAsBytes(),
            base64Decode(cover),
          );
          final stored = await repository.getBookById(imported.id);
          expect(stored!.format, format);
          expect(stored.title, imported.title);
          expect(stored.author, imported.author);
          expect(stored.fileUrl, imported.fileUrl);
          expect(stored.coverUrl, imported.coverUrl);
          expect(stored.pageCount, imported.pageCount);
          expect(await controller.openLibraryHints(imported), (
            isbn: '9780306406157',
            language: 'ru',
          ));
          expect(
            selector.types!.single.extensions,
            containsAll(['fb2', 'fb2.zip', 'zip']),
          );
          expect(
            selector.types!.single.mimeTypes,
            containsAll(['application/x-fictionbook+xml', 'application/zip']),
          );
        },
      );
    }

    test(
      'a missing title falls back without retaining the compound suffix',
      () async {
        final payload = fictionBook.replaceFirst(
          '<book-title>Offline stories</book-title>',
          '',
        );
        final file = await File(
          '${directory.path}/My story.fb2.zip',
        ).writeAsBytes(zip({'story.fb2': payload}));
        FileSelectorPlatform.instance = _SelectedBook(file.path);
        await container.read(booksControllerProvider.notifier).importBook();
        expect(
          container.read(booksControllerProvider).requireValue.single.title,
          'My story',
        );
      },
    );

    for (final invalid in [
      'broken.fb2',
      'arbitrary.zip',
      'multiple.fb2.zip',
      'invalid.zip',
    ]) {
      test('$invalid leaves no new row or library copy', () async {
        final bytes = switch (invalid) {
          'broken.fb2' => utf8.encode('<html><body>Not a book</body></html>'),
          'arbitrary.zip' => zip({'readme.txt': 'Not a book'}),
          'multiple.fb2.zip' => zip({
            'one.fb2': fictionBook,
            'two.fb2': fictionBook,
          }),
          _ => zip({'broken.fb2': '<FictionBook>'}),
        };
        final file = await File(
          '${directory.path}/$invalid',
        ).writeAsBytes(bytes);
        FileSelectorPlatform.instance = _SelectedBook(file.path);
        await expectLater(
          container.read(booksControllerProvider.notifier).importBook(),
          throwsA(anything),
        );
        expect(container.read(booksControllerProvider).requireValue, isEmpty);
        expect(await repository.getAllBooks(), isEmpty);
        expect(await File(file.path).readAsBytes(), bytes);
        for (final folder in ['books', 'covers']) {
          final created = Directory('${directory.path}/$folder');
          if (await created.exists())
            expect(await created.list().toList(), isEmpty);
        }
      });
    }

    test(
      'imports an FB2 book whose Android picker copy was renamed to .bin',
      () async {
        final bytes = utf8.encode(fictionBook);
        final file = await File(
          '${directory.path}/Thinking Fast and Slow.bin',
        ).writeAsBytes(bytes);
        FileSelectorPlatform.instance = _SelectedBook(file.path);
        await container.read(booksControllerProvider.notifier).importBook();
        final imported = container
            .read(booksControllerProvider)
            .requireValue
            .single;
        expect(imported.format, 'fb2');
        expect(imported.fileUrl, endsWith('.fb2'));
        expect(imported.title, 'Offline stories');
      },
    );

    test(
      'imports a zipped FB2 whose Android picker copy was renamed to .bin',
      () async {
        final bytes = zip({'book.fb2': fictionBook});
        final file = await File(
          '${directory.path}/archive.bin',
        ).writeAsBytes(bytes);
        FileSelectorPlatform.instance = _SelectedBook(file.path);
        await container.read(booksControllerProvider.notifier).importBook();
        final imported = container
            .read(booksControllerProvider)
            .requireValue
            .single;
        expect(imported.format, 'fb2.zip');
        expect(imported.fileUrl, endsWith('.fb2.zip'));
      },
    );

    test(
      'rejects an arbitrary .bin file that does not contain a supported book',
      () async {
        final file = await File(
          '${directory.path}/payload.bin',
        ).writeAsBytes([0, 1, 2, 3, 4]);
        FileSelectorPlatform.instance = _SelectedBook(file.path);
        await expectLater(
          container.read(booksControllerProvider.notifier).importBook(),
          throwsA(isA<UnsupportedError>()),
        );
        expect(container.read(booksControllerProvider).requireValue, isEmpty);
      },
    );

    test(
      'importExternalBook reuses existing library entry when content hash matches',
      () async {
        final file = await File(
          '${directory.path}/external.fb2',
        ).writeAsBytes(utf8.encode(fictionBook));
        final controller = container.read(booksControllerProvider.notifier);
        final first = await controller.importExternalBook(path: file.path);
        final second = await controller.importExternalBook(path: file.path);
        expect(second.id, first.id);
        expect(
          container.read(booksControllerProvider).requireValue,
          hasLength(1),
        );
      },
    );
  });

  test(
    'a mounted Library refreshes after repeated article saves without losing existing books',
    () async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      final repository = BooksLocalRepository(database);
      getIt.registerSingleton<BooksLocalRepository>(repository);
      final existing = BookDto(
        id: 'existing',
        title: 'Existing book',
        format: 'epub',
        createdAt: DateTime(2026, 10, 28),
      );
      await repository.saveBook(existing);
      final container = ProviderContainer();
      final subscription = container.listen(
        booksControllerProvider,
        (_, __) {},
      );
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await getIt.reset();
        await database.close();
      });
      expect(
        (await container.read(
          booksControllerProvider.future,
        )).map((book) => book.id),
        ['existing'],
      );

      for (final id in ['article-one', 'article-two']) {
        final article = BookDto(
          id: id,
          title: id,
          format: 'epub',
          createdAt: existing.createdAt,
        );
        await repository.saveBook(article, isSaved: false);
        await repository.markSaved(id);
        container.invalidate(booksControllerProvider);
        final visible = await container.read(booksControllerProvider.future);
        expect(visible.map((book) => book.id), containsAll(['existing', id]));
      }
      expect(
        (await container.read(
          booksControllerProvider.future,
        )).map((book) => book.id).toSet(),
        {'existing', 'article-one', 'article-two'},
      );
    },
  );
}
