import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../l10n/app_localizations.dart';
import '../domain/models/book_dto.dart';
import '../domain/book_format.dart';

bool get _usesNativeShare =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

bool get bookFileClipboardAvailable => switch (defaultTargetPlatform) {
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => true,
  _ => false,
};

const _bookFileClipboard = MethodChannel('dev.0xfaced.lira/file_clipboard');

String bookExportActionLabel(BuildContext context) {
  final l10n = AppLocalizations.of(context)!;
  return _usesNativeShare ? l10n.bookShare : l10n.exportBook;
}

/// Shares a readably named file on mobile, or saves a copy on desktop.
/// Cancellation is silent; only a completed desktop copy reports success.
Future<void> exportBook(
  BuildContext context,
  BookDto book, {
  Rect? shareOrigin,
}) => _exportBook(context, book, shareOrigin: shareOrigin);

/// Puts a readably named copy on the system clipboard.
Future<void> copyBookToClipboard(BuildContext context, BookDto book) =>
    _exportBook(context, book, toClipboard: true);

Future<void> _exportBook(
  BuildContext context,
  BookDto book, {
  Rect? shareOrigin,
  bool toClipboard = false,
}) async {
  if (!context.mounted) return;
  final l10n = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  final origin = !toClipboard && _usesNativeShare
      ? _shareOrigin(context, shareOrigin)
      : null;
  void showMessage(String message) {
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Directory? temporary;
  try {
    final extension = book.format.trim().toLowerCase();
    if (!isSupportedBookFormat(extension)) {
      showMessage(l10n.bookExportUnsupportedFormat);
      return;
    }
    final path = book.fileUrl;
    if (path == null || path.isEmpty || !await File(path).exists()) {
      showMessage(l10n.bookExportFileMissing);
      return;
    }
    final source = File(path);
    if (toClipboard) {
      if (!bookFileClipboardAvailable) {
        throw UnsupportedError('File clipboard is only supported on desktop');
      }
      temporary = await (await getTemporaryDirectory()).createTemp(
        'lira-book-export-',
      );
      final copied = await source.copy(
        p.join(
          temporary.path,
          _exportFilename(book.title, extension, directoryPath: temporary.path),
        ),
      );
      await _bookFileClipboard.invokeMethod<void>(
        'copyFile',
        copied.absolute.path,
      );
      // A clipboard URL can be pasted later, even after Lira exits. Leave its
      // immutable copy in OS-managed temporary storage, not a timer or finally.
      temporary = null;
      showMessage(l10n.bookFileCopied);
      return;
    }
    final filename = _exportFilename(book.title, extension);
    final (mime, uti) = switch (extension) {
      'epub' => ('application/epub+zip', 'org.idpf.epub-container'),
      'pdf' => ('application/pdf', 'com.adobe.pdf'),
      'fb2' => ('application/x-fictionbook+xml', 'public.xml'),
      'fb2.zip' => ('application/zip', 'public.zip-archive'),
      _ => throw StateError('Unsupported file format: $extension'),
    };
    if (_usesNativeShare) {
      // share_plus ignores XFile names/overrides for files with a real path.
      // Its Android implementation copies through the supplied path using its
      // basename; an app-private symlink avoids copying the book twice. iOS
      // hands the URL to the receiving activity, so it needs a regular file.
      temporary = await (await getTemporaryDirectory()).createTemp(
        'lira-book-export-',
      );
      final sharedPath = p.join(temporary.path, filename);
      if (defaultTargetPlatform == TargetPlatform.android) {
        await Link(sharedPath).create(source.absolute.path);
      } else {
        await source.copy(sharedPath);
      }
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(sharedPath, mimeType: mime)],
          sharePositionOrigin: origin,
        ),
      );
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        // Sheet completion is not a guarantee that a receiving app has finished
        // reading. Let the OS reclaim this unique copy, as with clipboard files.
        temporary = null;
      }
    } else {
      final location = await getSaveLocation(
        suggestedName: filename,
        acceptedTypeGroups: [
          XTypeGroup(
            label: extension.toUpperCase(),
            extensions: [extension],
            mimeTypes: [mime],
            uniformTypeIdentifiers: [uti],
          ),
        ],
      );
      if (location == null) return;
      // Resolve symlinks before identity comparison; identical itself compares
      // a link rather than its target. Identity also catches hard links.
      final destination = File(location.path);
      if (await destination.exists() &&
          await FileSystemEntity.identical(
            await source.resolveSymbolicLinks(),
            await destination.resolveSymbolicLinks(),
          )) {
        showMessage(l10n.bookExportSameFile);
        return;
      }
      await source.copy(location.path);
      showMessage(l10n.bookExportSaved(location.path));
    }
  } catch (_) {
    showMessage(toClipboard ? l10n.bookCopyFileError : l10n.bookExportError);
  } finally {
    if (temporary != null) {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException {
        // Best effort after an error or Android's completed native cache copy.
      }
    }
  }
}

String _exportFilename(
  String title,
  String extension, {
  String? directoryPath,
}) {
  final suffix = '.$extension';
  var name = title
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f-\x9f]'), '_')
      .trim();
  if (name.toLowerCase().endsWith(suffix)) {
    name = name.substring(0, name.length - suffix.length);
  }
  name = name.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (name.isEmpty) name = 'book';
  // Windows reserves these names even when followed by another extension.
  final reservedName = RegExp(
    r'^(con|prn|aux|nul|conin\$|conout\$|com[1-9¹²³]|lpt[1-9¹²³])$',
    caseSensitive: false,
  );
  if (reservedName.hasMatch(name.split('.').first.trimRight())) {
    name = '_$name';
  }
  // Most filesystems allow 255 bytes per component. Keep complete Unicode
  // scalars rather than imposing an arbitrary character count on book titles.
  final byteBudget = 255 - suffix.length;
  final unitBudget =
      defaultTargetPlatform == TargetPlatform.windows && directoryPath != null
      ? 259 - directoryPath.length - 1 - suffix.length
      : 255 - suffix.length;
  final buffer = StringBuffer();
  var bytes = 0;
  var units = 0;
  for (final rune in name.runes) {
    final runeBytes = rune <= 0x7f
        ? 1
        : rune <= 0x7ff
        ? 2
        : rune <= 0xffff
        ? 3
        : 4;
    final runeUnits = rune <= 0xffff ? 1 : 2;
    if (bytes + runeBytes > byteBudget || units + runeUnits > unitBudget) break;
    buffer.writeCharCode(rune);
    bytes += runeBytes;
    units += runeUnits;
  }
  name = buffer.toString().replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) {
    throw const FileSystemException('Temporary path leaves no room for a name');
  }
  // A very short Windows path budget can itself turn "Console" into "CON".
  if (reservedName.hasMatch(name.split('.').first.trimRight())) {
    name = '_${name.substring(0, name.length - 1)}';
  }
  return '$name$suffix';
}

Rect _shareOrigin(BuildContext context, Rect? requested) {
  final size = MediaQuery.sizeOf(context);
  final viewport = Offset.zero & size;
  if (requested != null && requested.isFinite && !requested.isEmpty) {
    final visible = requested.intersect(viewport);
    if (!visible.isEmpty) return visible;
  }
  final renderObject = context.findRenderObject();
  if (renderObject is RenderBox && renderObject.hasSize) {
    final route = (renderObject.localToGlobal(Offset.zero) & renderObject.size)
        .intersect(viewport);
    if (!route.isEmpty) {
      return Rect.fromCenter(center: route.center, width: 1, height: 1);
    }
  }
  return Rect.fromCenter(center: viewport.center, width: 1, height: 1);
}
