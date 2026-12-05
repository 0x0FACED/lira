import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'epub_parser.dart';
import 'fb2_parser_core.dart';

Future<ParsedEpub> parseBytes(Uint8List bytes, {required bool zipped}) {
  return Future.sync(() => parseFb2(InputStream(bytes), zipped: zipped));
}

Future<ParsedEpub> parseFile(String path, {required bool zipped}) {
  return Future.error(
    UnsupportedError('Local FB2 paths require a native platform'),
  );
}
