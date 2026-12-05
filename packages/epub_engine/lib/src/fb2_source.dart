import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

// Limits apply to actual inflation, not just untrusted ZIP size declarations.
const fb2MaxContentBytes = 64 * 1024 * 1024;
const _maxZipBytes = 80 * 1024 * 1024;

Uint8List readFb2Source(InputStreamBase input, {required bool zipped}) {
  if (!zipped) {
    if (input.length > fb2MaxContentBytes) {
      throw const FormatException('FB2 content exceeds 64 MiB');
    }
    return input.toUint8List();
  }
  final sourceLength = input.length;
  if (sourceLength > _maxZipBytes || sourceLength < 22) {
    throw const FormatException('Invalid or oversized FB2 ZIP');
  }
  // Preflight the directory before archive allocates or follows its offsets.
  final tailStart = sourceLength > 65557 ? sourceLength - 65557 : 0;
  final tail = input.subset(tailStart).toUint8List();
  final data = ByteData.sublistView(tail);
  var end = -1;
  for (var i = tail.length - 22; i >= 0; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50 &&
        i + 22 + data.getUint16(i + 20, Endian.little) == tail.length) {
      end = i;
      break;
    }
  }
  if (end < 0) throw const FormatException('Truncated FB2 ZIP directory');
  int word(int offset) => data.getUint16(end + offset, Endian.little);
  int dword(int offset) => data.getUint32(end + offset, Endian.little);
  final count = word(10);
  final directorySize = dword(12);
  final directoryOffset = dword(16);
  if (word(4) != 0 ||
      word(6) != 0 ||
      word(8) != count ||
      count == 0 ||
      count > 1024 ||
      directorySize > 1024 * 1024 ||
      directoryOffset + directorySize != tailStart + end) {
    throw const FormatException('Unsupported or corrupt FB2 ZIP directory');
  }
  final directory = ZipDirectory.read(input);
  if (directory.fileHeaders.length != count) {
    throw const FormatException('FB2 ZIP entry count mismatch');
  }
  final names = <String>{};
  ZipFileHeader? payload;
  var declaredTotal = 0;
  final ranges = <({int start, int end})>[];
  for (final header in directory.fileHeaders) {
    final name = header.filename.replaceAll('\\', '/');
    if (name.isEmpty ||
        name.startsWith('/') ||
        name.contains(':') ||
        name.split('/').any((part) => part == '..' || part == '.') ||
        !names.add(name.toLowerCase())) {
      throw const FormatException('Ambiguous or unsafe FB2 ZIP entry');
    }
    final file = header.file!;
    final mode = (header.externalFileAttributes ?? 0) >> 16;
    final kind = mode & 0xf000;
    final isDirectory = name.endsWith('/');
    if ((kind != 0 && kind != 0x8000 && kind != 0x4000) ||
        (kind == 0x4000 && !isDirectory) ||
        header.diskNumberStart != 0 ||
        (header.generalPurposeBitFlag & 0x41) != 0 ||
        (file.flags & 0x41) != 0 ||
        file.flags != header.generalPurposeBitFlag ||
        file.compressionMethod != header.compressionMethod ||
        (file.compressionMethod != ZipFile.zipCompressionStore &&
            file.compressionMethod != ZipFile.zipCompressionDeflate)) {
      throw const FormatException('Unsupported FB2 ZIP entry');
    }
    final size = header.uncompressedSize!;
    final compressed = header.compressedSize!;
    declaredTotal += size;
    if (size < 0 ||
        compressed < 0 ||
        declaredTotal > fb2MaxContentBytes ||
        file.uncompressedSize != size ||
        file.compressedSize != compressed ||
        file.crc32 != header.crc32 ||
        file.rawContent!.length != compressed ||
        (isDirectory && size != 0)) {
      throw const FormatException('Invalid or oversized FB2 ZIP entry');
    }
    final offset = header.localHeaderOffset!;
    if (offset < 0 || offset + 30 > directoryOffset) {
      throw const FormatException('Invalid FB2 ZIP local header');
    }
    final local = input.subset(offset, 30);
    local.skip(26);
    final nameLength = local.readUint16();
    final extraLength = local.readUint16();
    final entryEnd =
        offset +
        30 +
        nameLength +
        extraLength +
        compressed +
        ((file.flags & 8) != 0 ? 12 : 0);
    if (entryEnd > directoryOffset) {
      throw const FormatException('Truncated FB2 ZIP entry');
    }
    ranges.add((start: offset, end: entryEnd));
    if (!isDirectory && name.toLowerCase().endsWith('.fb2')) {
      if (payload != null) {
        throw const FormatException('FB2 ZIP must contain exactly one FB2');
      }
      payload = header;
    }
  }
  ranges.sort((a, b) => a.start.compareTo(b.start));
  for (var i = 1; i < ranges.length; i++) {
    if (ranges[i].start < ranges[i - 1].end) {
      throw const FormatException('Overlapping FB2 ZIP entries');
    }
  }
  if (payload == null) {
    throw const FormatException('FB2 ZIP must contain exactly one FB2');
  }
  Uint8List? bytes;
  // Verify ancillary entries too: a valid payload cannot hide corrupt members.
  for (final header in directory.fileHeaders) {
    final file = header.file!;
    final raw = file.rawContent!;
    final size = header.uncompressedSize!;
    final Uint8List decoded;
    if (file.compressionMethod == ZipFile.zipCompressionStore) {
      if (raw.length != size) {
        throw const FormatException('FB2 ZIP stored size mismatch');
      }
      decoded = raw.toUint8List();
    } else {
      final output = _BoundedOutput(size);
      Inflate.stream(raw, output);
      if (output.length != size || !raw.isEOS) {
        throw const FormatException('FB2 ZIP inflated size mismatch');
      }
      decoded = output.getBytes() as Uint8List;
    }
    if (getCrc32(decoded) != header.crc32) {
      throw const FormatException('FB2 ZIP checksum mismatch');
    }
    if (identical(header, payload)) bytes = decoded;
  }
  return bytes!;
}

class _BoundedOutput extends OutputStream {
  final int limit;

  _BoundedOutput(this.limit) : super(size: limit);

  void _reserve(int count) {
    if (count < 0 || length + count > limit) {
      throw const FormatException('FB2 ZIP inflation exceeds declared size');
    }
  }

  @override
  void writeByte(int value) {
    _reserve(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, [int? len]) {
    _reserve(len ?? bytes.length);
    super.writeBytes(bytes, len);
  }

  @override
  void writeInputStream(InputStreamBase stream) {
    _reserve(stream.length);
    super.writeInputStream(stream);
  }
}

String decodeFb2Text(Uint8List bytes) {
  if (bytes.isEmpty) throw const FormatException('Empty FB2 content');
  var offset = 0;
  String? encoding;
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    offset = 3;
    encoding = 'utf-8';
  } else if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
    offset = 2;
    encoding = 'utf-16le';
  } else if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
    offset = 2;
    encoding = 'utf-16be';
  } else if (bytes.length >= 4 &&
      bytes[0] == 0 &&
      bytes[1] == 0x3c &&
      bytes[2] == 0 &&
      bytes[3] == 0x3f) {
    encoding = 'utf-16be';
  } else if (bytes.length >= 4 &&
      bytes[0] == 0x3c &&
      bytes[1] == 0 &&
      bytes[2] == 0x3f &&
      bytes[3] == 0) {
    encoding = 'utf-16le';
  }
  if (encoding == null) {
    final prefix = latin1.decode(bytes.sublist(0, bytes.length.clamp(0, 512)));
    final declaration = RegExp(r'^\s*<\?xml\s[^?]*\?>').firstMatch(prefix);
    encoding = declaration == null
        ? 'utf-8'
        : RegExp(
                r'''encoding\s*=\s*["']([^"']+)["']''',
                caseSensitive: false,
              ).firstMatch(declaration.group(0)!)?.group(1)?.toLowerCase() ??
              'utf-8';
  }
  switch (encoding) {
    case 'utf-8':
    case 'utf8':
      return utf8.decode(Uint8List.sublistView(bytes, offset));
    case 'utf-16le':
    case 'utf-16be':
      if ((bytes.length - offset).isOdd) {
        throw const FormatException('Truncated UTF-16 FB2');
      }
      final endian = encoding == 'utf-16le' ? Endian.little : Endian.big;
      final data = ByteData.sublistView(bytes);
      final units = Uint16List((bytes.length - offset) ~/ 2);
      for (var i = 0; i < units.length; i++) {
        units[i] = data.getUint16(offset + i * 2, endian);
      }
      for (var i = 0; i < units.length; i++) {
        final unit = units[i];
        if (unit >= 0xd800 && unit <= 0xdbff) {
          if (++i == units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
            throw const FormatException('Invalid UTF-16 FB2 surrogate');
          }
        } else if (unit >= 0xdc00 && unit <= 0xdfff) {
          throw const FormatException('Invalid UTF-16 FB2 surrogate');
        }
      }
      return String.fromCharCodes(units);
    case 'windows-1251':
    case 'cp1251':
    case 'windows1251':
      return String.fromCharCodes(
        bytes.map((byte) {
          if (byte < 0x80) return byte;
          if (byte >= 0xc0) return 0x0410 + byte - 0xc0;
          return _windows1251[byte - 0x80];
        }),
      );
    default:
      throw FormatException('Unsupported FB2 encoding: $encoding');
  }
}

const _windows1251 = <int>[
  0x0402,
  0x0403,
  0x201a,
  0x0453,
  0x201e,
  0x2026,
  0x2020,
  0x2021,
  0x20ac,
  0x2030,
  0x0409,
  0x2039,
  0x040a,
  0x040c,
  0x040b,
  0x040f,
  0x0452,
  0x2018,
  0x2019,
  0x201c,
  0x201d,
  0x2022,
  0x2013,
  0x2014,
  0xfffd,
  0x2122,
  0x0459,
  0x203a,
  0x045a,
  0x045c,
  0x045b,
  0x045f,
  0x00a0,
  0x040e,
  0x045e,
  0x0408,
  0x00a4,
  0x0490,
  0x00a6,
  0x00a7,
  0x0401,
  0x00a9,
  0x0404,
  0x00ab,
  0x00ac,
  0x00ad,
  0x00ae,
  0x0407,
  0x00b0,
  0x00b1,
  0x0406,
  0x0456,
  0x0491,
  0x00b5,
  0x00b6,
  0x00b7,
  0x0451,
  0x2116,
  0x0454,
  0x00bb,
  0x0458,
  0x0405,
  0x0455,
  0x0457,
];
