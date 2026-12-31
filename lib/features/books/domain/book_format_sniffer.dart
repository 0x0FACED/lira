import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'book_format.dart';

/// Resolves a supported book format (`epub`, `pdf`, `fb2`, `fb2.zip`) from the
/// filename when explicit, or by inspecting file headers when the OS/picker
/// supplies an opaque or fallback extension such as `.bin`.
Future<String?> resolveBookFormat(
  String path, {
  String? fileName,
  String? mimeType,
}) async {
  for (final candidate in [fileName, p.basename(path)]) {
    if (candidate == null || candidate.trim().isEmpty) continue;
    final lower = candidate.trim().toLowerCase();
    if (lower.endsWith('.fb2.zip')) return 'fb2.zip';
    final suffix = p.extension(lower).replaceAll('.', '');
    if (suffix == 'zip') {
      final zipKind = await _sniffZipFormat(path);
      return zipKind ?? 'fb2.zip';
    }
    if (isSupportedBookFormat(suffix)) return suffix;
  }

  final sniffed = await _sniffBookFormatFromBytes(path);
  if (sniffed != null) return sniffed;

  final normalizedMime = mimeType?.trim().toLowerCase();
  return switch (normalizedMime) {
    'application/epub+zip' => 'epub',
    'application/pdf' => 'pdf',
    'application/x-fictionbook+xml' ||
    'application/x-fictionbook' ||
    'application/fb2' ||
    'application/x-fb2' => 'fb2',
    _ => null,
  };
}

String bookBaseTitleFromName(String filename, String resolvedFormat) {
  final lower = filename.toLowerCase();
  if (lower.endsWith('.$resolvedFormat')) {
    return filename.substring(0, filename.length - resolvedFormat.length - 1);
  }
  return p.basenameWithoutExtension(filename);
}

Future<String?> _sniffBookFormatFromBytes(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;

  final header = await _readHeader(file, 16 * 1024);
  if (header.isEmpty) return null;

  // PDF magic: %PDF-
  if (header.length >= 5 &&
      header[0] == 0x25 &&
      header[1] == 0x50 &&
      header[2] == 0x44 &&
      header[3] == 0x46 &&
      header[4] == 0x2D) {
    return 'pdf';
  }

  // ZIP magic: PK\x03\x04 or PK\x05\x06
  if (header.length >= 4 &&
      header[0] == 0x50 &&
      header[1] == 0x4B &&
      ((header[2] == 0x03 && header[3] == 0x04) ||
          (header[2] == 0x05 && header[3] == 0x06))) {
    return _sniffZipFormat(path);
  }

  // XML / FB2 header check (handles UTF-8, UTF-16LE/BE, and 8-bit encodings).
  if (_looksLikeFb2Header(header)) {
    return 'fb2';
  }

  return null;
}

Future<List<int>> _readHeader(File file, int maxBytes) async {
  final raf = await file.open();
  try {
    return await raf.read(maxBytes);
  } finally {
    await raf.close();
  }
}

Future<String?> _sniffZipFormat(String path) async {
  InputFileStream? stream;
  try {
    stream = InputFileStream(path);
    final directory = ZipDirectory.read(stream);
    var hasFb2 = false;
    for (final header in directory.fileHeaders) {
      final entry = header.filename.replaceAll('\\', '/').toLowerCase();
      if (entry == 'mimetype' || entry == 'meta-inf/container.xml') {
        return 'epub';
      }
      if (!entry.endsWith('/') && entry.endsWith('.fb2')) {
        hasFb2 = true;
      }
    }
    if (hasFb2) return 'fb2.zip';
  } catch (_) {
    return null;
  } finally {
    stream?.closeSync();
  }
  return null;
}

bool _looksLikeFb2Header(List<int> bytes) {
  final isUtf16 =
      bytes.length >= 2 &&
      ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
          (bytes[0] == 0xFE && bytes[1] == 0xFF));
  final filtered = isUtf16
      ? [for (final b in bytes) if (b != 0) b]
      : bytes;
  final text = latin1.decode(filtered, allowInvalid: true);
  return text.contains('<FictionBook');
}
