import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

import 'epub_parser.dart';
import 'fb2_parser_core.dart';

Future<ParsedEpub> parseBytes(Uint8List bytes, {required bool zipped}) {
  return Isolate.run(() => parseFb2(InputStream(bytes), zipped: zipped));
}

Future<ParsedEpub> parseFile(String path, {required bool zipped}) {
  return Isolate.run(() {
    final input = InputFileStream(path);
    try {
      return parseFb2(input, zipped: zipped);
    } finally {
      input.closeSync();
    }
  });
}
